function ConvertTo-KsJsonString {
    <# JSON string literal with non-ASCII escaped (\uXXXX), identical on PowerShell 5.1 and 7. #>
    param([AllowEmptyString()][string]$Value)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $Value.ToCharArray()) {
        $c = [int]$ch
        if ($c -eq 34) { [void]$sb.Append('\"') }
        elseif ($c -eq 92) { [void]$sb.Append('\\') }
        elseif ($c -eq 10) { [void]$sb.Append('\n') }
        elseif ($c -eq 13) { [void]$sb.Append('\r') }
        elseif ($c -eq 9) { [void]$sb.Append('\t') }
        elseif ($c -eq 8) { [void]$sb.Append('\b') }
        elseif ($c -eq 12) { [void]$sb.Append('\f') }
        elseif ($c -lt 32 -or $c -gt 126) { [void]$sb.Append(('\u{0:x4}' -f $c)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function ConvertTo-KsJson {
    <#
      Serializes ordered dictionaries, arrays, strings, booleans, integers and null with two-space
      indentation, the same bytes as Python's json.dumps(indent=2). Unsupported types throw.
    #>
    param([AllowNull()]$Value, [int]$Level = 0)
    $pad = '  ' * ($Level + 1)
    $end = '  ' * $Level
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [int] -or $Value -is [long]) { return [string]$Value }
    if ($Value -is [string]) { return (ConvertTo-KsJsonString $Value) }
    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.Count -eq 0) { return '{}' }
        $parts = foreach ($k in $Value.Keys) { $pad + (ConvertTo-KsJsonString ([string]$k)) + ': ' + (ConvertTo-KsJson -Value $Value[$k] -Level ($Level + 1)) }
        return "{`n" + (@($parts) -join ",`n") + "`n$end}"
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @($Value)
        if ($items.Count -eq 0) { return '[]' }
        $parts = foreach ($i in $items) { $pad + (ConvertTo-KsJson -Value $i -Level ($Level + 1)) }
        return "[`n" + (@($parts) -join ",`n") + "`n$end]"
    }
    throw "ConvertTo-KsJson: unsupported type $($Value.GetType().FullName)"
}
