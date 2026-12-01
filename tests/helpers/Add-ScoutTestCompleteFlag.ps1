#Requires -Version 7.0
# No Set-StrictMode here on purpose: this file is dot-sourced into test files, and a strict mode set here would change how THEIR
# fixtures and rule objects behave (hashtable keys that are absent throw under strict mode).

<#
    Issue #104. Test fixtures that predate the completeness flags say `<dataset>Measured = $true` and
    nothing else -- and a rule that Pass-es on absence now also needs `<dataset>Complete`. A fixture that
    says a dataset was read describes a read of ALL of it unless the test says otherwise, so this adds the
    sibling flags the collector would have written:

      * `<name>Complete` = the value of `<name>Measured`, and a null `<name>Reason`, wherever the fixture
        has a Measured flag and no Complete flag (so a test that sets Complete explicitly, to prove a
        partial read, is left alone);
      * `complete = $true` on diagnostic-coverage rows that have none;
      * `security.defenderPlansComplete` and `management.advisorScoresComplete` = $true when the fixture
        carries the dataset but not the flag.

    Governance flags are not touched: their fixtures already set the `...Available` flags the rules gate on.

    Returns a COPY (parsed back from JSON), never the caller's object.
#>
function Add-ScoutTestCompleteFlag {
    param([Parameter(Mandatory)] $Collect)

    $copy = $Collect | ConvertTo-Json -Depth 30 | ConvertFrom-Json -Depth 30

    function Add-Missing {
        param($Node, [string] $Name, $Value)
        if (-not $Node.PSObject.Properties[$Name]) { $Node | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
    }

    function Add-SiblingFlag {
        param($Node)
        if ($Node -isnot [System.Management.Automation.PSCustomObject]) { return }
        foreach ($property in @($Node.PSObject.Properties)) {
            if ($property.Name -like '*Measured' -and $property.Value -is [bool]) {
                $stem = $property.Name.Substring(0, $property.Name.Length - 'Measured'.Length)
                Add-Missing -Node $Node -Name "${stem}Complete" -Value ([bool]$property.Value)
                Add-Missing -Node $Node -Name "${stem}Reason" -Value $null
            }
            elseif ($property.Name -eq 'diagnosticCoverage') {
                foreach ($row in @($property.Value)) {
                    if ($row -is [System.Management.Automation.PSCustomObject]) { Add-Missing -Node $row -Name 'complete' -Value $true }
                }
            }
            elseif ($property.Value -is [System.Management.Automation.PSCustomObject]) {
                Add-SiblingFlag -Node $property.Value
            }
        }
    }

    foreach ($section in 'domains', 'opsPosture', 'hybrid') {
        if ($copy.PSObject.Properties[$section]) { Add-SiblingFlag -Node $copy.$section }
    }
    if ($copy.PSObject.Properties['security'] -and $copy.security -is [System.Management.Automation.PSCustomObject] -and $copy.security.PSObject.Properties['defenderPlans']) {
        Add-Missing -Node $copy.security -Name 'defenderPlansComplete' -Value $true
        Add-Missing -Node $copy.security -Name 'defenderPlansReason' -Value $null
    }
    if ($copy.PSObject.Properties['finops'] -and $copy.finops -is [System.Management.Automation.PSCustomObject] -and $copy.finops.PSObject.Properties['available']) {
        Add-Missing -Node $copy.finops -Name 'complete' -Value ([bool]$copy.finops.available)
        Add-Missing -Node $copy.finops -Name 'reason' -Value $null
    }
    if ($copy.PSObject.Properties['management'] -and $copy.management -is [System.Management.Automation.PSCustomObject] -and $copy.management.PSObject.Properties['advisorScores']) {
        Add-Missing -Node $copy.management -Name 'advisorScoresComplete' -Value $true
        Add-Missing -Node $copy.management -Name 'advisorScoresReason' -Value $null
    }
    return $copy
}
