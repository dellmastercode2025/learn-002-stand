# =====================================================================
#  Наведение порядка в решениях моделей. Выполняется на компьютере, без обращения к моделям:
#  1. одинаковые файлы (совпадает содержимое) получают одну и ту же папку;
#  2. темы и наименования ВНД, которые отличаются только написанием, сводятся к одному названию;
#  3. одна тема лежит в одной папке, а не в нескольких.
#  Файлы, которые положил сам пользователь, документы ДСП и файлы с паролем не затрагиваются.
# =====================================================================

function Get-LooseKey([string]$s) {
    # Ключ для сравнения названий без различия «е» и «ё»
    return ((Get-NormKey $s) -replace 'ё', 'е')
}

function Get-VndLooseKey([string]$s) {
    # Наименование ВНД без названия своей организации:
    # «Устав» и «Устав ТОО НМСК Казмортрансфлот» - один документ. Чужие организации (КМГ и другие) остаются в ключе.
    $k = Get-LooseKey $s
    $k = $k -replace '\b(тоо|нмск|кмтф|kmtf|казмортрансфлот\p{L}*)\b', ' '
    $k = ($k -replace '\s+', ' ').Trim()
    $k = $k -replace ' и (его|ее|их) (до|дзо|дочерн\p{L}*|зависим\p{L}*)( .*)?$', ''
    $k = $k -replace ' и (его|ее|их)$', ''
    return $k.Trim()
}

function Test-TidyRecord($rec) {
    # Запись, решение по которой можно уточнять
    if ($rec.missing -or -not $rec.an) { return $false }
    if ($rec.status -eq 'dsp' -or $rec.status -eq 'protected' -or $rec.status -eq 'locked') { return $false }
    if ($rec.unit -and -not $rec.unitMain) { return $false }
    if ($rec.placed -and $rec.placedBy -eq 'пользователь') { return $false }
    return $true
}

function Get-MajorName($counts) {
    # Название, которое встречается чаще других; при равенстве - более короткое, затем по алфавиту
    $best = ''
    foreach ($n in @($counts.Keys | Sort-Object)) {
        if (-not $best -or $counts[$n] -gt $counts[$best] -or ($counts[$n] -eq $counts[$best] -and $n.Length -lt $best.Length)) { $best = $n }
    }
    return $best
}

function Join-DuplicateDecisions {
    # Одинаковые файлы: если повторная проверка решила их судьбу по-разному, берётся решение большинства
    $thr = Get-OptNum 'ПорогУверенности'
    $groups = @{}
    foreach ($rec in $script:Db.Records.Values) {
        if (-not (Test-TidyRecord $rec) -or -not $rec.hash) { continue }
        $m = Get-Str $rec.an 'method'
        if (-not (Test-AiMethod $m) -or $m -like '*правила ВНД*') { continue }
        if (-not $groups.ContainsKey($rec.hash)) { $groups[$rec.hash] = New-Object System.Collections.ArrayList }
        [void]$groups[$rec.hash].Add($rec)
    }
    $changed = 0
    foreach ($h in @($groups.Keys)) {
        $list = @($groups[$h] | Sort-Object { $_.rel })
        if ($list.Count -lt 2) { continue }
        $votes = @{}; $sample = @{}
        foreach ($rec in $list) {
            if (Test-GoesToReview $rec) { continue }
            $f = Get-Str $rec.an 'folder'
            if (-not (Get-FolderTemplate $f)) { continue }
            $key = $f + '|' + (Get-LooseKey (Get-Str $rec.an 'review_topic')) + '|' + (Get-LooseKey (Get-Str $rec.an 'vnd_name')) + '|' + (Get-LooseKey (Get-Str $rec.an 'insurance_kind'))
            $votes[$key] = 1 + [int]$votes[$key]
            if (-not $sample.ContainsKey($key)) { $sample[$key] = $rec }
        }
        if ($votes.Count -eq 0) { continue }
        $best = ''
        foreach ($k in @($votes.Keys | Sort-Object)) { if (-not $best -or $votes[$k] -gt $votes[$best]) { $best = $k } }
        $src = $sample[$best]
        foreach ($rec in $list) {
            if ([object]::ReferenceEquals($rec, $src) -or $rec.placed) { continue }
            $f = Get-Str $rec.an 'folder'
            $key = $f + '|' + (Get-LooseKey (Get-Str $rec.an 'review_topic')) + '|' + (Get-LooseKey (Get-Str $rec.an 'vnd_name')) + '|' + (Get-LooseKey (Get-Str $rec.an 'insurance_kind'))
            if ($key -eq $best -and -not (Test-GoesToReview $rec)) { continue }
            foreach ($fld in @('folder', 'review_topic', 'vnd_name', 'insurance_kind', 'title', 'doc_type')) { $rec.an[$fld] = (Get-Str $src.an $fld) }
            $rec.an.confidence = [Math]::Max($thr, [double](Get-Val $src.an 'confidence' 0))
            $rec.an.note = Limit-Text ("Такой же файл, как «$($src.name)»: папка взята у него. " + (Get-Str $rec.an 'note')) 400
            $changed++
            Write-Log "  одинаковые файлы: $($rec.rel) -> как $($src.rel)"
        }
    }
    return $changed
}

function Join-TopicSpellings {
    # Темы, которые отличаются только написанием, и темы, разбросанные по нескольким папкам
    $counts = @{}       # ключ темы -> @{ написание -> число файлов }
    $recs = New-Object System.Collections.ArrayList
    foreach ($rec in $script:Db.Records.Values) {
        if (-not (Test-TidyRecord $rec)) { continue }
        $t = Get-Str $rec.an 'review_topic'
        if (-not $t) { continue }
        $k = Get-LooseKey $t
        if (-not $k) { continue }
        if (-not $counts.ContainsKey($k)) { $counts[$k] = @{} }
        $counts[$k][$t] = 1 + [int]$counts[$k][$t]
        [void]$recs.Add($rec)
    }
    $renamed = 0
    $canon = @{}
    foreach ($k in @($counts.Keys)) { $canon[$k] = Get-MajorName $counts[$k] }
    foreach ($rec in $recs) {
        $t = Get-Str $rec.an 'review_topic'
        $c = $canon[(Get-LooseKey $t)]
        if ($c -and $c -cne $t) { $rec.an.review_topic = $c; $renamed++ }
    }
    # Одна тема - одна папка: файлы темы собираются там, где их больше
    $byTopic = @{}
    foreach ($rec in $recs) {
        $f = Get-Str $rec.an 'folder'
        if ($f -notlike '*{тема}*' -or (Test-GoesToReview $rec)) { continue }
        $k = Get-LooseKey (Get-Str $rec.an 'review_topic')
        if (-not $byTopic.ContainsKey($k)) { $byTopic[$k] = @{} }
        $byTopic[$k][$f] = 1 + [int]$byTopic[$k][$f]
    }
    $moved = 0
    foreach ($rec in $recs) {
        if ($rec.placed) { continue }
        $f = Get-Str $rec.an 'folder'
        if ($f -notlike '*{тема}*' -or (Test-GoesToReview $rec)) { continue }
        $k = Get-LooseKey (Get-Str $rec.an 'review_topic')
        if ($byTopic[$k].Count -lt 2) { continue }
        $major = Get-MajorName $byTopic[$k]
        if ($major -and $major -ne $f -and (Get-FolderTemplate $major)) {
            $rec.an.folder = $major
            $rec.an.note = Limit-Text ("Тема «$(Get-Str $rec.an 'review_topic')» собрана в одной папке. " + (Get-Str $rec.an 'note')) 400
            $moved++
        }
    }
    return @{ Renamed = $renamed; Moved = $moved }
}

function Join-VndSpellings {
    # Наименования ВНД, которые отличаются только написанием или названием своей организации
    $counts = @{}
    $recs = New-Object System.Collections.ArrayList
    foreach ($rec in $script:Db.Records.Values) {
        if (-not (Test-TidyRecord $rec)) { continue }
        if ((Get-Str $rec.an 'folder') -notlike '*{наименование ВНД}*') { continue }
        $v = Get-Str $rec.an 'vnd_name'
        if (-not $v) { continue }
        $k = Get-VndLooseKey $v
        if (-not $k) { continue }
        if (-not $counts.ContainsKey($k)) { $counts[$k] = @{} }
        $counts[$k][$v] = 1 + [int]$counts[$k][$v]
        [void]$recs.Add($rec)
    }
    $renamed = 0
    foreach ($rec in $recs) {
        if ($rec.placed) { continue }
        $v = Get-Str $rec.an 'vnd_name'
        $c = Get-MajorName $counts[(Get-VndLooseKey $v)]
        if ($c -and $c -cne $v) { $rec.an.vnd_name = $c; $renamed++ }
    }
    return $renamed
}

function Invoke-LocalTidy {
    if (-not (Get-OptBool 'НаводитьПорядокВНазваниях')) { return }
    $dup = 0; $tp = @{ Renamed = 0; Moved = 0 }; $vnd = 0
    try {
        $dup = Join-DuplicateDecisions
        $tp = Join-TopicSpellings
        $vnd = Join-VndSpellings
    } catch { Warn ('Наведение порядка в названиях выполнено не полностью: ' + (Get-ErrText $_)) }
    if ($dup + $tp.Renamed + $tp.Moved + $vnd -gt 0) {
        Say ("  Порядок в названиях (без обращения к модели): одинаковых файлов сведено в одну папку - {0}, тем с разным написанием исправлено - {1}, файлов собрано к своей теме - {2}, наименований ВНД исправлено - {3}." -f $dup, $tp.Renamed, $tp.Moved, $vnd)
        Save-Db
    }
}
