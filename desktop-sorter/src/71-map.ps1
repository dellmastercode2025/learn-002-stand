# =====================================================================
#  Карта раскладки: готовое решение пользователя, в какую папку положить каждый файл.
#  Это файл «Карта раскладки.csv» рядом с программой (разделитель - точка с запятой, UTF-8):
#     Код;Исходный путь;Папка;Действие;Проверить;Имя
#  Код            - код файла из плана разбора;
#  Исходный путь  - где файл лежал, когда составлялась карта (запасной способ найти файл);
#  Папка          - куда положить, путь от рабочего стола; пусто - файл не трогается;
#  Действие       - пояснение для строк без папки («Оставить на месте», «Определить дело»…);
#  Проверить      - что человеку стоит проверить по этому файлу, попадает в примечание плана;
#  Имя            - необязательно: своё название файла вместо подобранного программой (без даты и расширения).
#  Строка с действием «Проверить предложение» показывается в плане с предлагаемой папкой, но файл не перемещается,
#  пока пользователь не подтвердит её в файле «План разбора.xlsx» (столбец «Подтверждаю»).
#  Пока карта есть, она важнее решений модели: шаги с моделью, которые подбирают папки
#  (повторная проверка, темы, порядок в больших папках), не выполняются.
#  Документы ДСП и занятые файлы карта не затрагивает. Файлы, которые пользователь переложил сам, остаются где лежат.
# =====================================================================

$script:MapMark = 'Карта раскладки'
$script:PendMark = 'ждёт подтверждения'
$script:Map = @{ Active = $false; ById = @{}; ByRel = @{}; Count = 0; Path = ''; Stats = @{ Move = 0; Hold = 0; Absent = 0; Check = 0; Pend = 0 } }

function Test-MapDir([string]$dir) {
    # Папка из карты: только путь внутри рабочего стола, из допустимых для Windows названий
    if (-not $dir) { return $true }
    if ($dir.Length -gt 200 -or $dir.StartsWith('\') -or $dir.Contains(':') -or $dir.Contains('/')) { return $false }
    foreach ($s in $dir.Split('\')) {
        if (-not $s -or $s -eq '.' -or $s -eq '..') { return $false }
        if ($s -ne $s.Trim() -or $s.EndsWith('.')) { return $false }
        if ($s.IndexOfAny([char[]]'<>"|?*') -ge 0) { return $false }
        foreach ($ch in $s.ToCharArray()) { if ([int]$ch -lt 32) { return $false } }
        if ($s -match '^(con|prn|aux|nul|com\d|lpt\d)$') { return $false }
    }
    return $true
}

function Read-PlacementMap {
    # Читает карту раскладки. Нет файла - программа работает как раньше.
    $script:Map = @{ Active = $false; ById = @{}; ByRel = @{}; Count = 0; Path = ''; Stats = @{ Move = 0; Hold = 0; Absent = 0; Check = 0; Pend = 0 } }
    $name = (Get-Opt 'КартаРаскладки').Trim()
    if (-not $name) { return }
    $p = $name
    if (-not [IO.Path]::IsPathRooted($p)) { $p = [IO.Path]::Combine($script:ProgramDir, $name) }
    if (-not [IO.File]::Exists($p)) { return }
    $lines = $null
    try { $lines = @(Import-Csv -LiteralPath $p -Delimiter ';' -Encoding UTF8) }
    catch { throw ('Карта раскладки «' + $name + '» не читается: ' + (Get-ErrText $_)) }
    if ($lines.Count -eq 0) { return }
    $cols = @($lines[0].PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($need in @('Код', 'Папка')) {
        if ($cols -notcontains $need) { throw ('Карта раскладки «' + $name + '»: нет колонки «' + $need + '». Нужны колонки: Код; Исходный путь; Папка; Действие; Проверить.') }
    }
    $hasRel = ($cols -contains 'Исходный путь'); $hasAct = ($cols -contains 'Действие'); $hasChk = ($cols -contains 'Проверить'); $hasName = ($cols -contains 'Имя')
    $n = 1
    foreach ($l in $lines) {
        $n++
        $id = ([string]$l.'Код').Trim()
        $dir = (([string]$l.'Папка') -replace '\s+', ' ').Trim().Trim('\')
        if (-not (Test-MapDir $dir)) { throw ("Карта раскладки «$name», строка ${n}: папка «$dir» не подходит. Нужен путь внутри рабочего стола без знаков < > : `" / | ? * и без точки или пробела в конце названия.") }
        $e = @{ Dir = $dir; Action = ''; Check = ''; Name = '' }
        if ($hasName) { $e.Name = (([string]$l.'Имя') -replace '\s+', ' ').Trim() }
        if ($hasAct) { $e.Action = ([string]$l.'Действие').Trim() }
        if ($hasChk) { $e.Check = (([string]$l.'Проверить') -replace '\s+', ' ').Trim() }
        if ($id) { $script:Map.ById[$id] = $e }
        if ($hasRel) {
            $rel = ([string]$l.'Исходный путь').Trim().Trim('\')
            if ($rel) { $script:Map.ByRel[$rel.ToLowerInvariant()] = $e }
        }
        $script:Map.Count++
    }
    $script:Map.Active = ($script:Map.Count -gt 0)
    $script:Map.Path = $p
}

function Get-MapEntry($rec) {
    if (-not $script:Map.Active) { return $null }
    if ($script:Map.ById.ContainsKey($rec.id)) { return $script:Map.ById[$rec.id] }
    foreach ($r in @($rec.origRel, $rec.rel)) {
        if ($r) { $k = ([string]$r).ToLowerInvariant(); if ($script:Map.ByRel.ContainsKey($k)) { return $script:Map.ByRel[$k] } }
    }
    return $null
}

function Set-MapRow($row) {
    # Заполняет строку плана по карте. Возвращает $true, если строка решена картой.
    $rec = $row.Rec
    if ($rec.placed -and $rec.placedBy -eq 'пользователь') { return $false }     # файл переложил сам пользователь
    if ($rec.placed -and [bool]$rec.keepName) { return $false }                  # страница комплекта, который уже перенесён целиком
    $e = Get-MapEntry $rec
    if (-not $e) {
        if ($rec.placed) { return $false }
        $row.Movable = $false
        $row.Note = 'файла нет в карте раскладки, оставлен на месте'
        $script:Map.Stats.Absent++
        return $true
    }
    $check = ''
    if ($e.Check) { $check = 'Проверить: ' + $e.Check }
    if (-not $e.Dir) {
        $row.Movable = $false
        # Отложенный файл может уехать вместе со своим комплектом (страницы одного скана); «оставить на месте» - нет
        if ($e.Action -notlike 'Оставить*') { $row.MapHold = $true }
        $why = $e.Action; if (-not $why) { $why = 'папка не назначена' }
        $row.Note = ("по карте раскладки остаётся на месте ($why). " + $check).Trim()
        $script:Map.Stats.Hold++
        return $true
    }
    $row.Movable = $true; $row.Template = $script:MapMark; $row.DstDir = $e.Dir
    $row.Note = $check
    # Файлы, которые по обычным правилам не переименовываются (ОСИ, HTML-инструменты, архивы), сохраняют имя и здесь:
    # иначе перестанут работать файлы запуска и ссылки внутри инструментов
    if ($rec.an) {
        $old = ((Get-Str $rec.an 'folder') -replace '\\?\{.*$', '').Trim('\')
        if ($old -and (Test-NoRenameDir $old)) { $row.NoRename = $true }
    }
    if ($e.Name) { $row.MapName = ConvertTo-SafeName $e.Name }
    $script:Map.Stats.Move++
    if ($check) { $script:Map.Stats.Check++ }
    # «Проверить предложение»: папка показывается в плане, файл ждёт подтверждения
    if ($e.Action -like 'Проверить*') { $row.Pending = $true }
    return $true
}

function Get-MapUnitDir($unit) {
    # Папка, которая переносится целиком (инструмент, проект): место определяется по файлам внутри неё.
    # Если все они идут в одну ветку, берётся общая часть путей; иначе - папка, куда идёт больше всего файлов.
    $dirs = @{}; $all = New-Object System.Collections.ArrayList
    foreach ($rec in $script:Db.Records.Values) {
        if ($rec.missing -or -not $rec.unit) { continue }
        if (-not [string]::Equals([string]$rec.unit, [string]$unit.Folder, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $e = Get-MapEntry $rec
        if ($e -and $e.Dir) { $dirs[$e.Dir] = 1 + [int]$dirs[$e.Dir]; [void]$all.Add($e.Dir) }
    }
    if ($all.Count -eq 0) { return '' }
    $parts = ([string]$all[0]).Split('\')
    $n = $parts.Length
    foreach ($d in $all) {
        $p = ([string]$d).Split('\')
        $i = 0
        while ($i -lt $n -and $i -lt $p.Length -and [string]::Equals($parts[$i], $p[$i], [StringComparison]::OrdinalIgnoreCase)) { $i++ }
        $n = $i
    }
    if ($n -ge 4) { return (($parts[0..($n - 1)]) -join '\') }
    return (Get-MajorName $dirs)
}
