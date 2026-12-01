#Requires -Version 7.0
# Issue #106. Found by the first live run of the sub-resource datasets against real resources:
#   1. a dataset with exactly ONE row was serialised as an object instead of an array, so a rule's
#      filter matched nothing and a countEquals-0 rule reported a clean Pass;
#   2. a swept sub-resource row was dropped as a duplicate of a Resource Graph row with the same id;
#   3. a blank entry in an array counted as an entry.
Set-StrictMode -Version Latest

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:InvokeCollectText = Get-Content (Join-Path $script:RepoRoot 'src/collect/Invoke-Collect.ps1') -Raw
    $script:ArmChildText = Get-Content (Join-Path $script:RepoRoot 'src/collect/Get-ScoutArmChildResource.ps1') -Raw
    . (Join-Path $script:RepoRoot 'src/collect/ConvertFrom-ScoutInventory.ps1')
}

Describe 'A one-row dataset stays an array (issue #106)' {
    It 'PowerShell unrolls a one-element array returned from an if expression (the trap)' {
        $unrolled = if ($true) { @([pscustomobject]@{ a = 1 }) } else { @() }
        $unrolled -is [array] | Should -BeFalse -Because 'this is the language behaviour the guards below exist for'
        $kept = @(if ($true) { [pscustomobject]@{ a = 1 } })
        $kept -is [array] | Should -BeTrue
    }

    It 'Invoke-Collect assigns no dataset through a bare if expression that returns arrays' {
        $pattern = '\$r\[''\w+''\]\s*=\s*if \(.*\) \{ @\(.*\) \} else \{ @\(\) \}'
        $hits = @([regex]::Matches($script:InvokeCollectText, $pattern))
        $hits.Count | Should -Be 0 -Because 'a one-row dataset assigned this way becomes a bare object; wrap the whole expression in @(...)'
    }

    It 'Invoke-Collect normalises every typed and swept dataset to an array before building collect.json' {
        $script:InvokeCollectText | Should -Match 'Issue #106 -- a dataset is ALWAYS an array'
        $script:InvokeCollectText | Should -Match '\$r\.ContainsKey\(\$datasetKey \+ ''Measured''\)'
    }

    It 'a one-row array serialises as a JSON array, a bare object does not' {
        $row = [pscustomobject]@{ hasRedundantOrigins = $false }
        ([pscustomobject]@{ originGroups = @($row) } | ConvertTo-Json -Depth 4 -Compress) | Should -Match '"originGroups":\['
        ([pscustomobject]@{ originGroups = $row } | ConvertTo-Json -Depth 4 -Compress) | Should -Match '"originGroups":\{'
    }
}

Describe 'A swept sub-resource row is not dropped for sharing an id with a Resource Graph row (issue #106)' {
    BeforeAll {
        $profileId = '/subscriptions/00000000-0000-0000-0000-00000000000a/resourceGroups/rg-a/providers/Microsoft.Cdn/profiles/afd-a'
        $endpointId = "$profileId/afdEndpoints/ep-a"
        $script:Resources = @(
            # Resource Graph indexes Front Door endpoints, so this row arrives first with the same id.
            [pscustomobject]@{ id = $endpointId; name = 'ep-a'; type = 'microsoft.cdn/profiles/afdendpoints'; subscriptionId = '00000000-0000-0000-0000-00000000000a'; resourceGroup = 'rg-a'; location = 'global'; properties = [pscustomobject]@{} }
            [pscustomobject]@{
                id = $endpointId; name = 'ep-a'; TYPE = 'AZSC/ARMChild/AfdEndpoints'
                PARENTID = $profileId; PARENTTYPE = 'microsoft.cdn/profiles'; PARENTNAME = 'afd-a'; PARENTLOCATION = 'global'
                subscriptionId = '00000000-0000-0000-0000-00000000000a'; RESOURCEGROUP = 'rg-a'
                properties = [pscustomobject]@{ enabledState = 'Enabled'; provisioningState = 'Succeeded' }
            }
        )
        $script:Shaped = ConvertFrom-ScoutInventory -Resources $script:Resources -ResourceContainers @() -SourceOperations @()
    }

    It 'keeps the swept endpoint row' {
        @($script:Shaped['afdEndpoints']).Count | Should -Be 1
        $script:Shaped['afdEndpoints'][0].name | Should -Be 'ep-a'
    }

    It 'still de-duplicates two rows of the same type and id' {
        $twice = @($script:Resources[1], $script:Resources[1])
        $shaped = ConvertFrom-ScoutInventory -Resources $twice -ResourceContainers @() -SourceOperations @()
        @($shaped['afdEndpoints']).Count | Should -Be 1
    }
}

Describe 'A blank array entry is not counted (issue #106)' {
    It 'the count helper ignores null and blank-string entries' {
        $script:ArmChildText | Should -Match 'Blank entries are not entries'
        $script:ArmChildText | Should -Match 'IsNullOrWhiteSpace\(\$_\)\) \}\)\.Count'
    }
}
