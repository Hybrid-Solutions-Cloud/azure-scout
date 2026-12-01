#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
    The compiled ARM reference walker (src/pipeline/Initialize-ScoutArmReferenceWalker.ps1) must find
    exactly what the PowerShell walk finds, at the same paths, in the same order (#110). Every
    resource in the committed collector fixtures is walked both ways, plus objects built to hit each
    rule: key and property order, case, lists, nested dictionaries, value types, Uris, depth.
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:RepoRoot 'src/pipeline/Get-ScoutResourceCompleteness.ps1')

    function Format-Reference {
        param($References)
        @($References | Where-Object { $null -ne $_ } | ForEach-Object { '{0}|{1}|{2}' -f $_.TargetId, $_.PropertyPath, $_.RelationshipType }) -join "`n"
    }

    $script:Synthetic = @(
        [pscustomobject]@{
            b         = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Network/networkSecurityGroups/nsg'
            A         = @{ zeta = '/subscriptions/s/x'; Alpha = @('/providers/Microsoft.Management/managementGroups/mg', 5, $null, @{ id = '/subscriptions/s/y' }) }
            when      = [datetime]'2026-01-01'; n = 3; u = [uri]'https://example.test'
            Beta      = 'not an id'; beta2 = '/SUBSCRIPTIONS/S/UPPER'; spaced = '/subscriptions/s/has space'
            subnets   = @([pscustomobject]@{ id = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Network/virtualNetworks/v/subnets/a' }, [pscustomobject]@{ id = '/subscriptions/s/z' })
            managedBy = '/subscriptions/s/rg'
        }
        (@{ level1 = @{ level2 = @{ level3 = @{ id = '/subscriptions/s/deep' } } } } | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
        @('/subscriptions/s/list-item', @{ nested = @('/providers/x/y') })
        '/subscriptions/s/a-bare-string'
        $null
    )
}

Describe 'Compiled ARM reference walker' {
    It 'compiles in this session' {
        Initialize-ScoutArmReferenceWalker | Should -BeTrue
    }

    It 'finds the same references, at the same paths, in the same order, for every fixture resource' {
        $inputs = foreach ($file in Get-ChildItem (Join-Path $script:RepoRoot 'tests/fixtures/collector-equivalence') -Filter '*.json') {
            $fixture = Get-Content $file.FullName -Raw | ConvertFrom-Json
            foreach ($collector in $fixture.collectors.PSObject.Properties) {
                foreach ($resource in @($collector.Value.resources)) {
                    if ($resource -and $resource.PSObject.Properties['properties']) { , $resource.properties }
                }
            }
        }
        @($inputs).Count | Should -BeGreaterThan 1000
        $different = @(foreach ($item in $inputs) {
                $powerShell = Format-Reference (Get-ScoutArmReference -InputObject $item -UsePowerShell)
                $compiled = Format-Reference (Get-ScoutArmReference -InputObject $item)
                if ($powerShell -ne $compiled) { "PowerShell:`n$powerShell`ncompiled:`n$compiled" }
            })
        $different.Count | Should -Be 0 -Because ($different | Select-Object -First 1)
    }

    It 'matches the PowerShell walk on objects built to hit each rule (<_>)' -ForEach @(0, 1, 2, 3, 4) {
        $item = $script:Synthetic[$_]
        Format-Reference (Get-ScoutArmReference -InputObject $item) | Should -Be (Format-Reference (Get-ScoutArmReference -InputObject $item -UsePowerShell))
    }

    It 'honours the maximum depth the same way' {
        $deep = $script:Synthetic[1]
        Format-Reference (Get-ScoutArmReference -InputObject $deep -MaximumDepth 3) | Should -Be (Format-Reference (Get-ScoutArmReference -InputObject $deep -MaximumDepth 3 -UsePowerShell))
        @(Get-ScoutArmReference -InputObject $deep -MaximumDepth 3).Count | Should -Be 0
        @(Get-ScoutArmReference -InputObject $deep -MaximumDepth 5).Count | Should -Be 1
    }

    It 'orders keys and properties case-insensitively, as Sort-Object does' {
        $paths = @(Get-ScoutArmReference -InputObject $script:Synthetic[0] | ForEach-Object PropertyPath)
        $paths[0] | Should -Be 'properties.A.Alpha[0]'
        ($paths -join ',') | Should -Match 'properties\.b,properties\.beta2'
    }

    It 'falls back to the PowerShell walk when the compiled walker is unavailable' {
        $saved = $script:ScoutArmReferenceWalkerState
        try {
            $script:ScoutArmReferenceWalkerState = $false
            Format-Reference (Get-ScoutArmReference -InputObject $script:Synthetic[0]) | Should -Be (Format-Reference (Get-ScoutArmReference -InputObject $script:Synthetic[0] -UsePowerShell))
        }
        finally { $script:ScoutArmReferenceWalkerState = $saved }
    }
}
