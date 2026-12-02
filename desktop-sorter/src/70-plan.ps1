# =====================================================================
#  План разбора: папка назначения и новое имя для каждого файла
# =====================================================================

function Get-YearFromText([string]$s) {
    # Год из даты вида 12.03.2025 или 2025-03-12; 0, если года нет
    if (-not $s) { return 0 }
    $max = (Get-Date).Year + 3
    foreach ($m in [regex]::Matches($s, '(?<!\d)(19[89]\d|20\d\d)(?!\d)')) {
        $y = [int]$m.Value
        if ($y -ge 1980 -and $y -le $max) { return $y }
    }
    return 0
}

function Get-MtimeYear($rec) { return (ConvertFrom-TicksText $rec.mtime).ToLocalTime().Year }

function Get-DefaultCertKind {
    foreach ($k in $script:Cfg.CertKinds) { if ($k.Name -eq 'Прочие') { return $k.Name } }
    return $script:Cfg.CertKinds[$script:Cfg.CertKinds.Count - 1].Name
}

function Expand-FolderTemplate($template, $rec, $an) {
    # Заполняет подстановки в пути папки. Возвращает '' если нужных сведений нет.
    $parts = New-Object System.Collections.ArrayList
    foreach ($s in $template.Segs) {
        $v = $s
        if ($s -eq '{год договора}') {
            $y = Get-YearFromText (Get-Str $an 'doc_date')
            if ($y -eq 0) { $y = Get-MtimeYear $rec }
            $v = [string]$y
        } elseif ($s -eq '{год страхования}') {
            $y = Get-YearFromText (Get-Str $an 'insurance_start')
            if ($y -eq 0) { $y = Get-MtimeYear $rec }
            $v = [string]$y
        } elseif ($s -eq '{год изменения}') { $v = [string](Get-MtimeYear $rec) }
        elseif ($s -eq '{вид сертификата}') {
            $v = Get-Str $an 'cert_kind'
            if (-not $v) { $v = Get-DefaultCertKind }
        } elseif ($s -eq '{вид страхования}') {
            $v = Resolve-InsKind (Get-Str $an 'insurance_kind')
            if (-not $v) { $v = 'Другие виды страхования' }
        } elseif ($s -eq '{наименование ВНД}') {
            $v = Add-VndName (Get-Str $an 'vnd_name')
            if (-not $v) { return '' }
        } elseif ($s -eq '{тема}') {
            # Подпапка по теме; если темы нет, файл кладётся прямо в папку уровнем выше
            $v = ConvertTo-SafeName (Get-Str $an 'review_topic')
            if (-not $v) { continue }
        } elseif ($s.StartsWith('{')) { return '' }
        [void]$parts.Add($v)
    }
    return ($parts -join '\')
}

function Test-NoRenameDir([string]$dir) {
    if ($script:Cfg.ArchiveFolder -and (Test-RelUnder $dir $script:Cfg.ArchiveFolder)) { return $true }
    foreach ($p in $script:Cfg.NoRename) { if (Test-RelUnder $dir $p) { return $true } }
    return $false
}

function Get-CounterpartyKey([string]$s) {
    # Название контрагента без организационно-правовой формы, для сравнения
    $k = ' ' + (Get-NormKey $s) + ' '
    foreach ($w in @('тоо', 'ао', 'ооо', 'зао', 'пао', 'оао', 'ип', 'жшс', 'ақ', 'нао', 'гкп', 'ргп', 'llp', 'llc', 'ltd', 'limited', 'inc', 'co', 'company', 'corp', 'gmbh', 'plc', 'sa', 'bv', 'pte')) {
        $k = $k.Replace(" $w ", ' ')
    }
    return ($k -replace '\s+', ' ').Trim()
}

function Get-WordSet([string]$s) {
    $set = @{}
    foreach ($w in ((Get-NormKey $s) -split ' ')) { if ($w.Length -ge 4) { $set[$w] = $true } }
    return $set
}

function Find-ConclusionGroups($rows) {
    # Заключение по рискам и договор, которые лежат в одной папке и относятся к одной теме
    # (тот же контрагент или тот же номер документа), кладутся в отдельную общую папку.
    $concFolder = Get-StaticPrefix $script:Cfg.GroupTemplate
    $byDir = @{}
    foreach ($row in $rows) {
        if ($row.Kind -ne 'file' -or -not $row.Movable -or -not $row.An) { continue }
        $d = (Get-RelParent $row.Rec.rel).ToLowerInvariant()
        if (-not $byDir.ContainsKey($d)) { $byDir[$d] = New-Object System.Collections.ArrayList }
        [void]$byDir[$d].Add($row)
    }
    $used = @{}
    foreach ($d in @($byDir.Keys)) {
        $list = $byDir[$d]
        $concs = @($list | Where-Object {
            $_.Template -eq $concFolder -and
                -not (Get-Val $_.An 'is_conclusion_attachment' $false) -and
                ($concFolder -ne $script:Cfg.ConclusionFolder -or
                    (Get-Str $_.An 'doc_type') -match '\bзаключение\b' -or
                    (Get-ConclusionHeadingType (Get-NameNoExt $_.Rec.name)) -eq 'заключение')
        })
        if ($concs.Count -eq 0) { continue }
        $assign = @{}
        foreach ($row in $list) {
            if ($concs -contains $row) { continue }
            $isAttach = [bool](Get-Val $row.An 'is_conclusion_attachment' $false)
            $isContract = ($row.Template -like '*{год договора}*')
            if (-not $isAttach -and -not $isContract) { continue }
            $ck = Get-CounterpartyKey (Get-Str $row.An 'counterparty')
            $num = Get-NormKey (Get-Str $row.An 'doc_number')
            $matches2 = New-Object System.Collections.ArrayList
            foreach ($c in $concs) {
                $cck = Get-CounterpartyKey (Get-Str $c.An 'counterparty')
                $cnum = Get-NormKey (Get-Str $c.An 'doc_number')
                $same = $false
                if ($ck -and $cck -and ($ck -eq $cck -or ($ck.Length -ge 4 -and $cck.Contains($ck)) -or ($cck.Length -ge 4 -and $ck.Contains($cck)))) { $same = $true }
                if ($num -and $cnum -and $num -eq $cnum) { $same = $true }
                if ($isAttach -and $concs.Count -eq 1) { $same = $true }
                if ($same) { [void]$matches2.Add($c) }
            }
            if ($matches2.Count -eq 1) { $assign[$row.Rec.id] = $matches2[0] }
            elseif ($matches2.Count -gt 1) {
                # Несколько подходящих заключений: выбираем по совпадению слов в предмете, иначе не объединяем
                $mine = Get-WordSet ((Get-Str $row.An 'subject') + ' ' + (Get-Str $row.An 'title'))
                $best = $null; $bestN = 0; $tie = $false
                foreach ($c in $matches2) {
                    $theirs = Get-WordSet ((Get-Str $c.An 'subject') + ' ' + (Get-Str $c.An 'title'))
                    $n = 0
                    foreach ($w in $mine.Keys) { if ($theirs.ContainsKey($w)) { $n++ } }
                    if ($n -gt $bestN) { $bestN = $n; $best = $c; $tie = $false } elseif ($n -eq $bestN) { $tie = $true }
                }
                if ($best -and $bestN -gt 0 -and -not $tie) { $assign[$row.Rec.id] = $best }
            }
        }
        foreach ($c in $concs) {
            $members = @($list | Where-Object { $assign.ContainsKey($_.Rec.id) -and $assign[$_.Rec.id] -eq $c })
            if ($members.Count -eq 0) { continue }
            $title = Get-Str $c.An 'title'
            if (-not $title) { $title = Get-NameNoExt $c.Rec.name }
            $name = Limit-Text (ConvertTo-SafeName $title) (Get-OptInt 'МаксДлинаПапкиВНД')
            if (-not $name) { continue }
            $base = $name; $n = 2
            while ($used.ContainsKey($name.ToLowerInvariant()) -or [IO.Directory]::Exists((Join-Rel $script:Root (Join-RelParts $concFolder $name)))) {
                $name = "$base ($n)"; $n++
            }
            $used[$name.ToLowerInvariant()] = $true
            $dir = Join-RelParts $concFolder $name
            $c.DstDir = $dir; $c.Group = $name
            foreach ($m in $members) { $m.DstDir = $dir; $m.Group = $name; $m.Note = (($m.Note + ' идёт вместе с заключением').Trim()) }
        }
    }
}

function Get-PlannedName($rec, $an, [bool]$noRename) {
    # Имя по шаблону «Название ДД-ММ-ГГГГ.расширение». Возвращает @{ Name; Base }
    $name = $rec.name
    if ($noRename) { return @{ Name = $name; Base = '' } }
    $ext = ''
    $i = $name.LastIndexOf('.')
    $stem = $name
    if ($i -gt 0) { $ext = $name.Substring($i); $stem = $name.Substring(0, $i) }
    $stamp = Get-DateStamp $rec.mtime
    $core = $stem
    # Название по содержимому: если включено в настройках, Claude даёт название каждому файлу,
    # даже когда исходное имя понятное. Файлы, которым программа уже дала имя, заново не называются.
    $byContent = ''
    if ((Get-OptBool 'НазыватьВсеФайлыПоСодержимому') -and $an -and (Test-AiMethod (Get-Str $an 'method')) -and -not $rec.nameBase) {
        $byContent = ConvertTo-SafeName (Get-Str $an 'title')
    }
    $m = [regex]::Match($stem, '^(.*\S)\s+(\d{2}-\d{2}-\d{4})$')
    if ($byContent) {
        return @{ Name = ($byContent + ' ' + $stamp + $ext); Base = $byContent; Stamp = $stamp; Ext = $ext }
    }
    if ($m.Success) {
        if ($m.Groups[2].Value -eq $stamp) {
            # Файл уже назван по шаблону, повторно не переименовывается
            return @{ Name = $name; Base = $m.Groups[1].Value }
        }
        if ($rec.nameBase -and [string]::Equals($m.Groups[1].Value, $rec.nameBase, [StringComparison]::OrdinalIgnoreCase)) {
            # Название присвоила программа, а файл с тех пор изменился: обновляется только дата
            $core = $m.Groups[1].Value
        }
        # иначе дата в имени - это дата самого документа, она сохраняется
    }
    $informative = -not (Test-BadName $core)
    if ($an -and $informative -and (Test-AiMethod (Get-Str $an 'method')) -and -not [bool](Get-Val $an 'name_informative' $true) -and -not $rec.nameBase) { $informative = $false }
    if (-not $informative -and $an) {
        $t = ConvertTo-SafeName (Get-Str $an 'title')
        if ($t) { $core = $t }
    }
    $core = ConvertTo-SafeName $core
    if (-not $core) { $core = 'Файл' }
    return @{ Name = ($core + ' ' + $stamp + $ext); Base = $core; Stamp = $stamp; Ext = $ext }
}

function Resolve-TargetName([string]$dstDir, [string]$base, [string]$stamp, [string]$ext, [string]$selfRel, $taken) {
    # Подбирает имя без совпадений и в пределах допустимой длины пути.
    # Возвращает @{ Name; Base } или @{ Error }.
    $maxPath = Get-OptInt 'МаксДлинаПути'
    $tail = ''
    if ($stamp) { $tail = ' ' + $stamp }
    # Для одинаковых названий запоминается последний выданный номер, чтобы не перебирать их заново
    $seqKey = ($dstDir + '|' + $base + '|' + $tail + '|' + $ext).ToLowerInvariant()
    $n = 1
    if ($script:NameSeq.ContainsKey($seqKey)) { $n = [int]$script:NameSeq[$seqKey] + 1 }
    $limit = $n + 5000
    while ($n -lt $limit) {
        $b = $base
        $suffix = ''
        if ($n -gt 1) { $suffix = " ($n)" }
        $room = $maxPath - ($script:Root.Length + 1 + $dstDir.Length + 1 + $suffix.Length + $tail.Length + $ext.Length)
        if ($room -lt 8) { return @{ Error = 'путь к файлу получается длиннее допустимого' } }
        if ($b.Length -gt $room) { $b = (Limit-Text $b $room) }
        $name = $b + $suffix + $tail + $ext
        $rel = Join-RelParts $dstDir $name
        $key = $rel.ToLowerInvariant()
        $free = $true
        if ($taken.ContainsKey($key)) { $free = $false }
        elseif (-not [string]::Equals($rel, $selfRel, [StringComparison]::OrdinalIgnoreCase) -and [IO.File]::Exists((Join-Rel $script:Root $rel))) { $free = $false }
        if ($free) { $taken[$key] = $true; $script:NameSeq[$seqKey] = $n; return @{ Name = $name; Base = ($b + $suffix) } }
        $n++
    }
    return @{ Error = 'не удалось подобрать свободное имя' }
}

function Test-ImageKit($imgs, [string]$folderName) {
    # Комплект сканов: у страниц общее название и номер («правление001», «HPSCANNER0454»),
    # либо у папки собственное название документа (а не «Новая папка», «screens», «фото»).
    $bases = @{}
    foreach ($r in $imgs) {
        $b = ((Get-NameNoExt $r.Rec.name) -replace '[\s_\-()\d]+$', '').Trim().ToLowerInvariant()
        if ($b.Length -ge 3) { $bases[$b] = 1 + [int]$bases[$b] }
    }
    $top = 0
    foreach ($v in $bases.Values) { if ($v -gt $top) { $top = $v } }
    if (($top * 5) -ge ($imgs.Count * 4)) { return $true }
    if ($folderName -match '^\d+$') { return $false }
    return ($folderName -notmatch '^(новая папка|new folder|screens?|скрин\w*|снимк\w*|фото\w*|photos?|pictures|images?|img|jpe?g|png|pdf|scans?|сканы?|assets|source|generated|fwd|разное|misc|word|excel)[\s\d()]*$')
}

function Join-ImageSets($rows) {
    # Папка со сканами страниц или фотографиями: картинки из одной папки не разлучаются.
    # Если большинство картинок папки идёт в одно место, туда же идут остальные файлы папки, а имена сохраняются
    # (иначе теряется порядок страниц). Папка с понятным названием переносится как подпапка.
    foreach ($row in $rows) { if (-not $row.Rec.placed) { $row.Rec.keepName = $false } }
    if (-not (Get-OptBool 'КартинкиИзОднойПапкиВместе')) { return }
    $byDir = @{}; $dirName = @{}
    foreach ($row in $rows) {
        if ($row.Kind -ne 'file') { continue }
        $rec = $row.Rec
        if ($rec.unit -or $rec.attachedTo) { continue }
        # При раскладке по карте комплект определяется по папке, где файлы лежали изначально:
        # прежний разбор мог уже перенести страницы, а карта составлена по исходным местам
        $d = Get-RelParent $rec.rel
        if ($script:Map.Active -and $rec.origRel) { $d = Get-RelParent ([string]$rec.origRel) }
        if (-not $d) { continue }                       # сам рабочий стол - не пачка
        $k = $d.ToLowerInvariant()
        if (-not $byDir.ContainsKey($k)) { $byDir[$k] = New-Object System.Collections.ArrayList; $dirName[$k] = $d }
        [void]$byDir[$k].Add($row)
    }
    foreach ($k in @($byDir.Keys)) {
        $list = $byDir[$k]
        $imgs = @($list | Where-Object { $script:ExtImage -contains $_.Rec.ext })
        if ($imgs.Count -lt 3 -or ($imgs.Count * 5) -lt ($list.Count * 4)) { continue }      # картинок меньше трёх или меньше 80 % файлов
        $srcDir0 = $dirName[$k]
        if (-not (Test-ImageKit $imgs (Get-RelName $srcDir0))) { continue }
        $mov = @($imgs | Where-Object { $_.Movable -and $_.DstDir -and $_.Template })
        $heldImgs = @($imgs | Where-Object { $_.ContainsKey('MapHold') -and $_.MapHold })
        if ($mov.Count -eq 0) { continue }
        if (-not $script:Map.Active -and $mov.Count -lt 3) { continue }
        $cnt = @{}; $sample = @{}
        foreach ($r in $mov) {
            $dk = $r.DstDir.ToLowerInvariant()
            $cnt[$dk] = 1 + [int]$cnt[$dk]
            if (-not $sample.ContainsKey($dk)) { $sample[$dk] = $r }
        }
        $best = ''
        foreach ($dk in @($cnt.Keys | Sort-Object)) { if (-not $best -or $cnt[$dk] -gt $cnt[$best]) { $best = $dk } }
        $pages = $mov.Count + $heldImgs.Count
        $kitName = Get-RelName $srcDir0
        if (($cnt[$best] * 5) -lt ($pages * 3)) {
            # явного большинства (60 %) нет
            if (-not $script:Map.Active) { continue }                   # обычный разбор: картинки раскладываются по одной
            # раскладка по карте: страницы указывают на разные дела, принадлежность комплекта неясна - он остаётся на месте целиком
            foreach ($r in $list) {
                $held = ($r.ContainsKey('MapHold') -and $r.MapHold)
                if (-not $r.Movable -and -not $held) { continue }
                $r.Movable = $false; $r.MapHold = $false; $r.Pending = $false; $r.DstDir = Get-RelParent $r.Rec.rel
                $r.Note = "Проверить: комплект сканов «$kitName». Страницы по карте относятся к разным делам, принадлежность комплекта неясна. Оставлен на месте целиком до решения."
            }
            continue
        }
        $mixed = ($cnt.Count -gt 1 -or $heldImgs.Count -gt 0)
        $unsure = ($script:Map.Active -and ($cnt[$best] * 5) -lt ($pages * 4))      # большинство меньше 80 %: нужно подтверждение
        $anyPend = (@($list | Where-Object { $_.ContainsKey('Pending') -and $_.Pending }).Count -gt 0)
        $src = $sample[$best]
        $srcDir = $srcDir0
        $folderName = ConvertTo-SafeName (Get-RelName $srcDir)
        $dst = $src.DstDir
        if ($folderName -and $folderName -notmatch '^(новая папка|new folder)[\s\d()]*$' -and $folderName -notmatch '^\d+$' -and
            -not [string]::Equals((Get-RelName $dst), $folderName, [StringComparison]::OrdinalIgnoreCase)) { $dst = Join-RelParts $dst $folderName }
        foreach ($r in $list) {
            $held = ($r.ContainsKey('MapHold') -and $r.MapHold)
            if (-not $r.Movable -and -not $held) { continue }
            if ($held) { $r.Movable = $true; $r.MapHold = $false; $r.Note = '' }
            $r.DstDir = $dst; $r.Template = $src.Template; $r.Rec.keepName = $true
            $r.Note = (("файлы из папки «{0}» держатся вместе, имена сохранены. " -f (Get-RelName $srcDir)) + $r.Note).Trim()
            # Комплект переезжает только целиком: если хоть одна страница ждёт подтверждения, ждут все
            if ($unsure -or $anyPend) { $r.Pending = $true }
            if ($mixed -and $script:Map.Active) {
                $r.Note = ("Проверить: страницы комплекта по карте относятся к разным делам, предложена папка большинства страниц. " + $r.Note).Trim()
            }
        }
    }
}

function New-PlanRow($rec, [string]$kind) {
    return @{
        Rec = $rec; Kind = $kind; An = $rec.an; Movable = $false; Template = ''
        DstDir = (Get-RelParent $rec.rel); DstName = $rec.name; Base = ''
        Action = 'нет'; Note = ''; Group = ''; Unit = $null
    }
}

$script:NameSeq = @{}

function Get-ReviewDir($rec, $an) {
    # Папка внутри «На разбор»: год из даты изменения файла, затем тема, которую предложила модель
    $base = $script:Cfg.ReviewFolder
    if (-not (Get-OptBool 'НаРазборПоГодамИТемам')) { return $base }
    $dir = Join-RelParts $base ([string](Get-MtimeYear $rec))
    $topic = ''
    if ($an) { $topic = ConvertTo-SafeName (Get-Str $an 'review_topic') }
    if ($topic) { $dir = Join-RelParts $dir $topic }
    return $dir
}

function Build-Plan([bool]$draft) {
    # Возвращает список строк плана. Черновик ($draft) - только папки назначения, без имён:
    # он нужен, чтобы найти большие папки до составления настоящего плана.
    $script:NameSeq = @{}
    $script:Map.Stats = @{ Move = 0; Hold = 0; Absent = 0; Check = 0; Pend = 0 }
    $thr = Get-OptNum 'ПорогУверенности'
    $rows = New-Object System.Collections.ArrayList
    $byRel = @{}
    # Папки инструментов, которые уже лежат в папках инструментов: их файлы не перемещаются
    $placedUnits = @{}
    foreach ($u in $script:Scan.Units) { if ($u.Kind -eq 'tool' -and $u.ContainsKey('Placed') -and $u.Placed) { $placedUnits[$u.Folder.ToLowerInvariant()] = $true } }
    foreach ($id in @($script:Db.Records.Keys | Sort-Object { $script:Db.Records[$_].rel })) {
        $rec = $script:Db.Records[$id]
        if ($rec.missing) { continue }
        if ($rec.unit -and -not $rec.unitMain) { continue }
        $row = New-PlanRow $rec 'file'
        $byRel[$rec.rel.ToLowerInvariant()] = $row
        [void]$rows.Add($row)
        if ($rec.attachedTo) { $row.Kind = 'attached'; continue }
        if ($rec.status -eq 'dsp') { $row.Note = 'документ ДСП: не отправлялся, не перемещается и не переименовывается'; continue }
        if ($rec.status -eq 'locked') { $row.Note = $rec.reason; continue }
        # Карта раскладки важнее решений модели
        if ($script:Map.Active -and (Set-MapRow $row)) { continue }
        $an = $rec.an
        if (-not $an) { $row.Note = 'файл не проанализирован'; continue }
        $note = Get-Str $an 'note'
        if ($note) { $row.Note = $note }
        if ($rec.unit -and $placedUnits.ContainsKey($rec.unit.ToLowerInvariant())) { $row.KeepDir = $true; continue }
        # Файл, который программа раньше положила в «На разбор», а повторная проверка нашла ему папку, раскладывается заново
        $reopen = ($rec.placed -and $rec.placedBy -ne 'пользователь' -and (Test-RelUnder (Get-RelParent $rec.rel) $script:Cfg.ReviewFolder) -and
            (Get-Str $an 'folder') -and (Get-Str $an 'folder') -ne $script:Cfg.ReviewFolder -and [double](Get-Val $an 'confidence' 0) -ge $thr -and (Get-Str $an 'second'))
        if ($rec.placed -and -not $reopen -and $rec.placedBy -ne 'пользователь' -and (Get-OptBool 'НаРазборПоГодамИТемам') -and (Test-RelUnder (Get-RelParent $rec.rel) $script:Cfg.ReviewFolder)) {
            # Файл в «На разбор»: если его тема изменилась (например, темы объединены), он переезжает в новую папку темы
            $want = Get-ReviewDir $rec $an
            if (-not [string]::Equals($want, (Get-RelParent $rec.rel), [StringComparison]::OrdinalIgnoreCase)) {
                $row.Movable = $true; $row.Template = $script:Cfg.ReviewFolder; $row.DstDir = $want
                $row.Note = ('тема в «На разбор» уточнена. ' + $row.Note).Trim()
                continue
            }
        }
        if ($rec.placed -and -not $reopen) {
            # Файл уже лежит на своём месте (разложен раньше или положен вами): папка не меняется
            $row.Template = ''
            $row.Movable = $false
            $row.KeepDir = $true
            continue
        }
        $row.Movable = $true
        $folder = Get-Str $an 'folder'
        $conf = [double](Get-Val $an 'confidence' 0)
        if ((Get-Str $an 'method') -eq 'по типу файла' -and $script:Cfg.ArchiveFolder) { $row.Template = $script:Cfg.ArchiveFolder; $row.DstDir = $script:Cfg.ArchiveFolder; continue }
        if ($rec.status -eq 'protected') { $row.Template = $script:Cfg.ProtectedFolder; $row.DstDir = $script:Cfg.ProtectedFolder; continue }
        if (-not $folder -or $folder -eq $script:Cfg.ReviewFolder) { $row.Template = $script:Cfg.ReviewFolder; $row.DstDir = (Get-ReviewDir $rec $an); continue }
        if ($conf -lt $thr) {
            $row.Template = $script:Cfg.ReviewFolder; $row.DstDir = (Get-ReviewDir $rec $an)
            $row.Note = (("уверенность {0:N2} ниже порога, предлагалась папка «{1}». " -f $conf, $folder) + $row.Note).Trim()
            continue
        }
        $t = Get-FolderTemplate $folder
        if (-not $t) { $row.Template = $script:Cfg.ReviewFolder; $row.DstDir = (Get-ReviewDir $rec $an); $row.Note = "папки «$folder» больше нет в настройках"; continue }
        $dir = Expand-FolderTemplate $t $rec $an
        if (-not $dir) {
            $row.Template = $script:Cfg.ReviewFolder; $row.DstDir = (Get-ReviewDir $rec $an)
            $row.Note = (("не удалось определить документ, к которому относится файл (папка «{0}»). " -f $folder) + $row.Note).Trim()
            continue
        }
        $row.Template = $t.Path
        $row.DstDir = $dir
        # Проверка по перечню судов
        $vessel = Get-Str $an 'vessel'
        if ($vessel -and $script:Cfg.Fleet.Count -gt 0) {
            $own = Find-FleetVessel $vessel (Get-Str $an 'vessel_imo')
            $third = ($t.Path -like 'Сторонние проекты*')
            if ($third -and $own) {
                $row.Template = $script:Cfg.ReviewFolder; $row.DstDir = (Get-ReviewDir $rec $an)
                $row.Note = ("судно «$vessel» есть в перечне судов КМТФ, а документ отнесён к сторонним проектам. " + $row.Note).Trim()
            } elseif (-not $third -and -not $own) {
                $row.Note = ("судна «$vessel» нет в перечне судов КМТФ, проверьте папку. " + $row.Note).Trim()
            }
        }
    }

    Find-ConclusionGroups $rows
    Join-ImageSets $rows
    if ($draft) { return ,($rows.ToArray()) }
    if (-not $script:Map.Active) { Add-Shelves $rows }

    # --- Папки, которые переносятся целиком
    $taken0 = @{}
    foreach ($u in $script:Scan.Units) {
        if ($u.Kind -eq 'tool') {
            # Папка инструмента, уже лежащая в папке инструментов, не трогается; при раскладке по карте место задаёт карта
            if ($u.ContainsKey('Placed') -and $u.Placed -and -not $script:Map.Active) { continue }
            if (-not $u.Main) { continue }
            $key = $u.Main.ToLowerInvariant()
            if (-not $byRel.ContainsKey($key)) { continue }
            $row = $byRel[$key]
            $placedUnit = ($u.ContainsKey('Placed') -and $u.Placed)
            if ($placedUnit -and -not (Get-MapUnitDir $u)) {
                # в карте для этой папки места нет: она остаётся в папке инструментов целиком
                $row.Movable = $false; $row.KeepDir = $true; $row.DstDir = Get-RelParent $row.Rec.rel
                continue
            }
            $row.Kind = 'unit'; $row.Unit = $u
            $nd = Get-DspInFolder $u.Folder
            if ($nd -gt 0) {
                # «Ни один документ ДСП не трогать»: папка с такими документами остаётся на месте целиком
                $row.Movable = $false; $row.KeepDir = $false; $row.DstDir = Get-RelParent $row.Rec.rel
                $row.Note = "в папке есть документы ДСП ($nd): папка не переносится и не переименовывается"
                continue
            }
            if ($script:Map.Active) {
                $ud = Get-MapUnitDir $u
                if ($ud) {
                    $row.Movable = $true; $row.Template = $script:MapMark; $row.DstDir = $ud; $row.MapHold = $false
                    $row.Note = 'папка переносится целиком, место взято из карты раскладки'
                } elseif ($u.ContainsKey('Project') -and $u.Project) {
                    $row.Movable = $false
                    $row.Note = 'папка с проектом: в карте раскладки для неё нет места, оставлена как есть'
                }
            }
        } elseif ($u.Kind -eq 'mail') {
            # Папка с почтой: остаётся на месте, только к названию добавляется дата создания
            if (-not $u.Main) { continue }
            $key = $u.Main.ToLowerInvariant()
            if (-not $byRel.ContainsKey($key)) { continue }
            $row = $byRel[$key]
            $row.Kind = 'unit'; $row.Unit = $u; $row.Mail = $true; $row.Movable = $false
            $row.DstDir = Get-RelParent $row.Rec.rel; $row.DstName = $row.Rec.name
            $nd = Get-DspInFolder $u.Folder
            if ($nd -gt 0) { $row.Note = "папка с почтой, не разбирается; в ней есть документы ДСП ($nd), поэтому папка не переименовывается"; continue }
            $folderName = Get-RelName $u.Folder
            $stamp = ([datetime]$u.Created).ToString('dd-MM-yyyy', $script:Inv)
            if ($folderName -match '\d{2}-\d{2}-\d{4}$') { $row.Note = 'папка с почтой, не разбирается'; continue }
            # Название по содержимому, если модель его предложила; иначе прежнее название
            $base = $folderName
            if ($script:Meta.ContainsKey('mailTitles') -and ($script:Meta.mailTitles -is [System.Collections.IDictionary])) {
                $mt = $script:Meta.mailTitles[$u.Folder.ToLowerInvariant()]
                if ($mt -and (Get-Str $mt 'title')) { $base = Get-Str $mt 'title' }
            }
            $newDir = Join-RelParts (Get-RelParent $u.Folder) ($base + ' ' + $stamp)
            # Новое название не должно сделать пути к письмам длиннее, чем открывает Windows (259 знаков):
            # название сокращается, а если и этого мало - папка остаётся с прежним названием
            $grow = $newDir.Length - $u.Folder.Length
            if ($grow -gt 0) {
                $longest = 0
                foreach ($sf in $script:Scan.Files) { if ($sf.Unit -eq $u.Folder -and $sf.Rel.Length -gt $longest) { $longest = $sf.Rel.Length } }
                $over = ($script:Root.Length + 1 + $longest + $grow) - 259
                if ($over -gt 0) {
                    $fit = $base.Length - $over
                    if ($fit -ge 12) {
                        $base = (Limit-Text $base $fit).Trim(' ', '.', ',', '-')
                        $newDir = Join-RelParts (Get-RelParent $u.Folder) ($base + ' ' + $stamp)
                    } else {
                        $row.Note = 'папка с почтой, не разбирается; название не изменено: с новым названием пути к письмам стали бы длиннее 259 знаков'
                        continue
                    }
                }
            }
            if ($taken0.ContainsKey($newDir.ToLowerInvariant()) -or [IO.Directory]::Exists((Join-Rel $script:Root $newDir))) {
                $row.Note = 'папка с почтой, не разбирается; папка с именем «' + (Get-RelName $newDir) + '» уже есть, название не изменено'; continue
            }
            $taken0[$newDir.ToLowerInvariant()] = $true
            $row.UnitDst = $newDir
            $row.Action = 'переименование папки'
            $row.Note = "папка с почтой «$folderName» получает название «$(Get-RelName $newDir)», её содержимое не трогается"
        } elseif ($u.Kind -eq 'page') {
            $key = $u.Main.ToLowerInvariant()
            if ($byRel.ContainsKey($key)) { $byRel[$key].Unit = $u; $byRel[$key].Kind = 'page' }
        }
    }

    # --- Имена и действия
    $taken = @{}
    foreach ($row in $rows) {
        $rec = $row.Rec
        if ($row.Kind -eq 'attached') { continue }
        if ($row.ContainsKey('Mail') -and $row.Mail) { continue }
        if (-not $row.Movable -and -not ($row.ContainsKey('KeepDir') -and $row.KeepDir)) { continue }
        $srcDir = Get-RelParent $rec.rel
        if ($row.Kind -eq 'unit') {
            # Папка инструмента переносится целиком и не переименовывается
            $folderName = Get-RelName $row.Unit.Folder
            $dst = Join-RelParts $row.DstDir $folderName
            if ([string]::Equals($dst, $row.Unit.Folder, [StringComparison]::OrdinalIgnoreCase)) { $row.Action = 'нет'; continue }
            if ($taken.ContainsKey($dst.ToLowerInvariant()) -or [IO.Directory]::Exists((Join-Rel $script:Root $dst))) {
                $row.Action = 'нет'; $row.Movable = $false
                $row.Note = ("в папке «$($row.DstDir)» уже есть папка «$folderName», инструмент оставлен на месте. " + $row.Note).Trim()
                continue
            }
            $taken[$dst.ToLowerInvariant()] = $true
            $row.UnitDst = $dst
            $row.DstName = $rec.name
            $row.Action = 'перенос папки целиком'
            continue
        }
        $noRename = ($row.Kind -eq 'page') -or (Test-NoRenameDir $row.DstDir) -or ($rec.status -eq 'unit') -or [bool]$rec.keepName -or ($row.ContainsKey('NoRename') -and $row.NoRename)
        $pn = Get-PlannedName $rec $row.An $noRename
        if (-not $noRename -and $row.ContainsKey('MapName') -and $row.MapName) {
            # Название задано в карте раскладки: к нему добавляется дата и расширение, как у остальных файлов
            $ext0 = Get-ExtRaw $rec.name
            $st0 = Get-DateStamp $rec.mtime
            $pn = @{ Name = ($row.MapName + ' ' + $st0 + $ext0); Base = $row.MapName; Stamp = $st0; Ext = $ext0 }
        }
        if ($noRename) {
            $res = Resolve-TargetName $row.DstDir (Get-NameNoExt $rec.name) '' (Get-ExtRaw $rec.name) $rec.rel $taken
        } elseif ($pn.ContainsKey('Stamp')) {
            $res = Resolve-TargetName $row.DstDir $pn.Base $pn.Stamp $pn.Ext $rec.rel $taken
        } else {
            # Имя уже по шаблону: оставляем как есть, проверяя только совпадения в новой папке
            $ext = Get-ExtRaw $rec.name
            $stem = $rec.name.Substring(0, $rec.name.Length - $ext.Length)
            # Дата в конце имени отделяется от названия: если путь длинный, обрезается название, а дата остаётся
            $ms = [regex]::Match($stem, '^(.*\S)\s+(\d{2}-\d{2}-\d{4})$')
            if ($ms.Success) { $res = Resolve-TargetName $row.DstDir $ms.Groups[1].Value $ms.Groups[2].Value $ext $rec.rel $taken }
            else { $res = Resolve-TargetName $row.DstDir $stem '' $ext $rec.rel $taken }
            if (-not $res.ContainsKey('Error')) { $res.Base = $pn.Base }
        }
        if ($res.ContainsKey('Error')) { $row.Action = 'нет'; $row.Movable = $false; $row.Note = ($res.Error + '. ' + $row.Note).Trim(); $row.DstDir = $srcDir; continue }
        $row.DstName = $res.Name
        $row.Base = $res.Base
        if ($row.Kind -eq 'page' -and $row.DstName -ne $rec.name) {
            # Сохранённую страницу переименовывать нельзя: перестанут работать ссылки на её папку
            $row.Action = 'нет'; $row.Movable = $false; $row.DstDir = $srcDir; $row.DstName = $rec.name
            $row.Note = ('в папке назначения уже есть страница с таким именем, оставлена на месте. ' + $row.Note).Trim()
            continue
        }
        $sameDir = [string]::Equals($row.DstDir, $srcDir, [StringComparison]::OrdinalIgnoreCase)
        $sameName = ($row.DstName -ceq $rec.name)
        if ($sameDir -and $sameName) { $row.Action = 'нет' }
        elseif ($sameDir) { $row.Action = 'переименование' }
        elseif ($sameName) { $row.Action = 'перемещение' }
        else { $row.Action = 'перемещение и переименование' }
        if ($row.Kind -eq 'page' -and $row.Action -ne 'нет') { $row.Action = 'перенос страницы с её папкой' }
        # Строка карты «Проверить предложение»: в плане видно, куда и под каким именем пойдёт файл, но он ждёт подтверждения
        if ($row.ContainsKey('Pending') -and $row.Pending -and $row.Action -ne 'нет') {
            $row.PendAction = $row.Action; $row.Action = $script:PendMark
            $script:Map.Stats.Pend++
        }
    }

    # --- Файлы запуска идут за своим инструментом
    foreach ($row in $rows) {
        if ($row.Kind -ne 'attached') { continue }
        $key = $row.Rec.attachedTo.ToLowerInvariant()
        if (-not $byRel.ContainsKey($key)) { continue }
        $main = $byRel[$key]
        $row.DstDir = $main.DstDir
        $row.Note = "файл запуска инструмента «$($main.Rec.name)», переносится вместе с ним"
        $srcDir = Get-RelParent $row.Rec.rel
        # Пока инструмент ждёт подтверждения, его файл запуска тоже остаётся на месте
        if ($main.Action -eq 'нет' -or $main.Action -eq $script:PendMark -or [string]::Equals($row.DstDir, $srcDir, [StringComparison]::OrdinalIgnoreCase)) { $row.DstDir = $srcDir; continue }
        $ext = Get-ExtRaw $row.Rec.name
        $stem = $row.Rec.name.Substring(0, $row.Rec.name.Length - $ext.Length)
        $res = Resolve-TargetName $row.DstDir $stem '' $ext $row.Rec.rel $taken
        if ($res.ContainsKey('Error') -or $res.Name -ne $row.Rec.name) { $row.DstDir = $srcDir; $row.Note += '; в папке назначения есть файл с таким именем, оставлен на месте'; continue }
        $row.Movable = $true
        $row.Action = 'перемещение'
    }
    return ,($rows.ToArray())
}

function Get-ExtRaw([string]$name) {
    $i = $name.LastIndexOf('.')
    if ($i -le 0) { return '' }
    return $name.Substring($i)
}
