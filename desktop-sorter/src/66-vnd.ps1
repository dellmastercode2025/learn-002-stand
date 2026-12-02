# =====================================================================
#  Документы ВНД по правилам, без обращения к модели.
#  Внутренние нормативные документы узнаются по коду в имени файла или папки
#  (KMTF-PR-002.1-12, СТП КМТФ.049), по коду формы (Ф.049.02), по папке со стандартами
#  и по виду документа в названии. Папка ВНД выбирается по номеру стандарта:
#  все файлы одного стандарта попадают в одну папку, формы - в её подпапку «Формы».
# =====================================================================

$script:VndRxKmtf = New-Object regex('(?i)KMTF[^\\]*?(?<![\p{L}])[\p{L}]{2}[-. _]?(\d{3})(?!\d)')
$script:VndRxStp  = New-Object regex('(?i)СТП[ _.\-]*КМТФ[ _.№\-]*(\d{3})(?!\d)')
$script:VndRxForm = New-Object regex('(?i)^\s*(?:форма\s+)?[ФF][ .№\-]*(\d{3})(?!\d)')
$script:VndRxType = New-Object regex('(?i)^\s*(?:проект\s+)?(?:политика|правила|положение|регламент|методика|рабочая инструкция|инструкция|стандарт|процедура|порядок|кодекс|руководство)(?![\p{L}])')
$script:VndNumName = @{}       # номер стандарта -> название папки ВНД
$script:VndStpDirs = @()
$script:VndTpl = ''; $script:VndFormTpl = ''

function Get-VndNumberFromText([string]$s) {
    if (-not $s) { return '' }
    $m = $script:VndRxKmtf.Match($s); if ($m.Success) { return $m.Groups[1].Value }
    $m = $script:VndRxStp.Match($s);  if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

function ConvertTo-VndName([string]$s) {
    # Название папки ВНД из имени файла или папки: без языка, года, пометок «проект» и «копия»
    $t = $s
    $t = [regex]::Replace($t, '(?i)^\s*формы\s+', '')
    $t = [regex]::Replace($t, '(?i)\((?:\d+|копия|copy)\)', ' ')
    $t = [regex]::Replace($t, '(?i)(?<![\p{L}])(?:рус|каз|англ|rus|kaz|eng|русский|казахский)(?![\p{L}])\.?', ' ')
    $t = [regex]::Replace($t, '(?i)^\s*проект\s+|\(\s*проект\s*\)|[\s,]+проект\s*$', ' ')
    $t = [regex]::Replace($t, '(?i)(?<![\p{L}])(?:утв\.|утверждён\p{L}*|финал\p{L}*|final|копия|на утрату)(?![\p{L}])\.?', ' ')
    $t = [regex]::Replace($t, '(?i)(?<![\p{L}])(?:(?:окончательн\p{L}*|итогов\p{L}*|последн\p{L}*)\s+)?(?:версия|вариант|редакция)(?![\p{L}])\s*\d*', ' ')
    $t = [regex]::Replace($t, '(?<![\d.\-])(?:19|20)\d{2}(?![\d.\-])\s*(?:г\.?|год\p{L}*)?', ' ')
    $t = [regex]::Replace($t, '[,;_]+', ' ')
    $t = ([regex]::Replace($t, '\s+', ' ')).Trim(' ', '.', '-')
    return (Limit-Text (ConvertTo-SafeName $t) (Get-OptInt 'МаксДлинаПапкиВНД'))
}

function Get-VndInfo([string]$rel) {
    # Ищет номер стандарта: сначала в имени файла, затем в папках от ближней к дальней
    $segs = @($rel -split '\\')
    $inStp = $false
    foreach ($s in $segs) { foreach ($d in $script:VndStpDirs) { if ([string]::Equals($s, $d, [StringComparison]::OrdinalIgnoreCase)) { $inStp = $true } } }
    $res = @{ Num = ''; Seg = ''; InStp = $inStp; FormCode = $false }
    $stem = Get-NameNoExt $segs[$segs.Count - 1]
    $n = Get-VndNumberFromText $stem
    # Код формы: «Ф.049.02» или «KMTF-F-02.1-12-PR-007.1-12». Название папки по нему не составляется.
    $isFormCode = ($stem -match '(?i)KMTF[-_. ]*F[-_. ]*\d')
    if ($n -and -not $isFormCode) { $res.Num = $n; $res.Seg = $stem; return $res }
    if (-not $n) {
        $m = $script:VndRxForm.Match($stem)
        if ($m.Success) { $n = $m.Groups[1].Value; $isFormCode = $true }
    }
    if ($n) { $res.Num = $n; $res.FormCode = $true }
    for ($i = $segs.Count - 2; $i -ge 0; $i--) {
        $k = Get-VndNumberFromText $segs[$i]
        if ($res.Num) {
            # Номер уже известен по коду формы: ищем папку того же стандарта, чтобы взять её название
            if ($k -eq $res.Num) { $res.Seg = $segs[$i]; return $res }
            continue
        }
        if ($k) { $res.Num = $k; $res.Seg = $segs[$i]; return $res }
        if ($inStp -and $segs[$i] -match '^\d{3}$') { $res.Num = $segs[$i]; return $res }
    }
    return $res
}

function Initialize-VndRules {
    $script:VndStpDirs = @((Get-Opt 'ПапкиСВНД') -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $script:VndTpl = ''; $script:VndFormTpl = ''
    foreach ($t in $script:Cfg.Folders) {
        if ($t.Segs[-1] -eq '{наименование ВНД}') { $script:VndTpl = $t.Path }
        elseif ($t.Segs.Count -ge 2 -and $t.Segs[-2] -eq '{наименование ВНД}') { $script:VndFormTpl = $t.Path }
    }
    # Название папки для каждого номера стандарта. Если модель уже уверенно назвала документ с таким
    # номером, берётся её название, чтобы у одного стандарта не появилось двух папок.
    $thr = Get-OptNum 'ПорогУверенности'
    $model = @{}; $derived = @{}
    foreach ($rec in $script:Db.Records.Values) {
        if ($rec.missing) { continue }
        $info = Get-VndInfo $rec.rel
        if (-not $info.Num) { continue }
        $num = $info.Num
        if ($rec.an -and (Get-Str $rec.an 'folder') -like '*{наименование ВНД}*' -and (Get-Str $rec.an 'vnd_name') -and
            (Test-AiMethod (Get-Str $rec.an 'method')) -and [double](Get-Val $rec.an 'confidence' 0) -ge $thr) {
            if (-not $model.ContainsKey($num)) { $model[$num] = @{} }
            $v = Get-Str $rec.an 'vnd_name'
            $model[$num][$v] = 1 + [int]$model[$num][$v]
        }
        if ($info.Seg) {
            $c = ConvertTo-VndName $info.Seg
            if ($c) {
                if (-not $derived.ContainsKey($num)) { $derived[$num] = @{} }
                $w = 1; if ($c -match '(?i)KMTF') { $w = 3 }     # новое обозначение KMTF-… предпочтительнее старого СТП КМТФ.…
                $derived[$num][$c] = $w + [int]$derived[$num][$c]
            }
        }
    }
    $script:VndNumName = @{}
    foreach ($num in @($model.Keys + $derived.Keys | Sort-Object -Unique)) {
        $src = $null
        if ($model.ContainsKey($num)) { $src = $model[$num] } else { $src = $derived[$num] }
        $best = @($src.Keys | Sort-Object { -[int]$src[$_] }, { $_ })[0]
        if ($best) { $script:VndNumName[$num] = $best }
    }
}

function Find-VndRule($rec, $an) {
    # Возвращает @{ Name; Form; Why } или $null, если по правилам папку ВНД определить нельзя
    if (-not $script:VndTpl) { return $null }
    $info = Get-VndInfo $rec.rel
    $stem = Get-NameNoExt $rec.name
    $parent = Get-RelName (Get-RelParent $rec.rel)
    $isForm = ($info.FormCode -or $stem -match '(?i)^\s*форма(?![\p{L}])' -or $parent -match '(?i)^формы(?![\p{L}])')
    if ($an) {
        if ((Get-Str $an 'doc_type') -match '(?i)^форма') { $isForm = $true }
        if ((Get-Str $an 'folder') -like '*{наименование ВНД}\*') { $isForm = $true }
    }
    $name = ''; $why = ''
    if ($info.Num) {
        if ($script:VndNumName.ContainsKey($info.Num)) { $name = $script:VndNumName[$info.Num] }
        elseif ($info.Seg) { $name = ConvertTo-VndName $info.Seg }
        if (-not $name) { $name = 'СТП КМТФ.' + $info.Num }
        $script:VndNumName[$info.Num] = $name
        $why = 'номер стандарта ' + $info.Num + ' в названии файла или папки'
    } elseif ($an -and (Get-Str $an 'folder') -like '*{наименование ВНД}*' -and (Get-Str $an 'vnd_name')) {
        $name = Get-Str $an 'vnd_name'
        $why = 'первая проверка отнесла файл к ВНД и назвала документ'
    } elseif ($info.InStp -and -not $isForm -and $script:VndRxType.IsMatch($stem)) {
        $name = ConvertTo-VndName $stem
        $why = 'файл лежит в папке со стандартами, вид документа указан в названии'
    }
    if (-not $name) { return $null }
    if ($isForm -and -not $script:VndFormTpl) { $isForm = $false }
    return @{ Name = $name; Form = $isForm; Why = $why }
}

function Get-VndLocalAnalysis($rec) {
    # Для файла, который ещё не отправлялся в модель: если это ВНД по правилам, модель не нужна
    if (-not (Get-OptBool 'ВНДПоПравилам')) { return $null }
    $r = Find-VndRule $rec $null
    if (-not $r) { return $null }
    $tpl = $script:VndTpl; if ($r.Form) { $tpl = $script:VndFormTpl }
    $an = New-LocalAnalysis 'правила ВНД' $tpl 0.85 ('Папка определена по правилам ВНД, без обращения к модели: ' + $r.Why)
    $an.vnd_name = $r.Name
    $an.second = 'v1'
    if ($r.Form) { $an.doc_type = 'форма' }
    return $an
}

function Invoke-VndRules {
    # Файлы, которые идут в «На разбор», но по правилам относятся к ВНД, раскладываются сразу
    if (-not (Get-OptBool 'ВНДПоПравилам')) { return }
    Initialize-VndRules
    $thr = Get-OptNum 'ПорогУверенности'
    $n = 0; $names = @{}
    foreach ($id in @($script:Db.Records.Keys | Sort-Object { $script:Db.Records[$_].rel })) {
        $rec = $script:Db.Records[$id]
        if (-not (Test-GoesToReview $rec)) { continue }
        if ($rec.unit -and -not $rec.unitMain) { continue }
        $r = Find-VndRule $rec $rec.an
        if (-not $r) { continue }
        $an = $rec.an
        $an.folder = $script:VndTpl; if ($r.Form) { $an.folder = $script:VndFormTpl }
        $an.vnd_name = Add-VndName $r.Name
        if (-not $an.vnd_name) { continue }
        $an.confidence = [Math]::Max($thr, 0.85)
        $m = Get-Str $an 'method'
        if (Test-AiMethod $m) { if ($m -notlike '*правила ВНД*') { $an.method = $m + ', правила ВНД' } } else { $an.method = 'правила ВНД' }
        $an.second = 'v1'
        $an.note = 'Папка определена по правилам ВНД, без обращения к модели: ' + $r.Why
        $names[$an.vnd_name] = $true
        $n++
        Write-Log "  правила ВНД: $($rec.rel) -> $($an.folder) [$($an.vnd_name)]"
    }
    if ($n -gt 0) { Say ("  Документы ВНД разложены по правилам, без обращения к модели: файлов {0}, папок ВНД {1}." -f $n, $names.Count) }
}
