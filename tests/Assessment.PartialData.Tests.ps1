#Requires -Version 7.0
#Requires -Modules Pester

<#
    Issue #104 -- scoring half of "a check never Pass-es or Fail-s on data that was only partly read".

    tests/Collect.Completeness.Tests.ps1 proves the collect says WHETHER every read answered. This
    file proves what the rule engine, the shipped rule files and the report do with that answer:

      * `assert.completeGate` holds back only the outcome that unread rows could overturn. A rule that
        passes on "no violating row" cannot Pass on partial data; a violation that WAS found is real and
        still Fails. A rule that fails on "no good row" cannot Fail on partial data; a good row found
        still Passes. Exactly which outcome is held back is a function of the assert type, tabulated here.
      * `_meta.failedQueries` -- a typed Resource Graph query that did not answer -- makes every rule that
        starts at the dataset it feeds NotAssessed, however the rule reads it (query, join, denominator).
      * The shipped rule files are checked structurally (every rule that gates on a swept dataset has the
        completeGate its dataset needs) and end to end (real rule ids, real YAML, a crafted collect).
      * The React report shows WHICH dataset was partial and how many scopes failed.
      * Drift compares a run with the previous run of the same tenant.

    No Azure connection. Everything is written under $TestDrive.
#>

BeforeAll {
    $env:AZURESCOUT_SKIP_UPDATE_CHECK = '1'
    $script:Root = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:Root 'AzureScout.psd1') -Force -ErrorAction Stop
    $script:Module = Get-Module AzureScout | Where-Object { $_.ModuleBase -eq $script:Root } | Select-Object -First 1
    Import-Module powershell-yaml

    # One rule through the real engine. The rule is a hashtable, exactly what ConvertFrom-Yaml hands it.
    function Invoke-OneRule {
        param([hashtable] $Rule, $Collect)
        & $script:Module { param($r, $c) Invoke-Rule -Rule $r -Collect $c -Area 'A' -Framework 'F' } $Rule $Collect
    }
    # Real rule files, real engine.
    function Invoke-RuleFile {
        param([string] $Pattern, $Collect)
        & $script:Module {
            param($p, $c)
            $json = $c | ConvertTo-Json -Depth 30 | ConvertFrom-Json -Depth 30
            @(Invoke-Assessment -Collect $json -RuleSet (Get-RuleSet -Patterns $p) -Assessment 'x')
        } $Pattern $Collect
    }

    $script:Reason = 'SqlDatabaseTde was read for 37 of 40 parent(s); 3 failed and 0 could not be read.'
    # A collect with one swept dataset (sqlTde) whose completeness and violations the cases vary.
    function New-DatasetCollect {
        param([bool] $Complete, [int] $Violations = 0, [bool] $FlagPresent = $true)
        $rows = @(if ($Violations -gt 0) { 1..$Violations | ForEach-Object { [pscustomobject]@{ name = "db$_"; enabled = $false } } }) +
            @([pscustomobject]@{ name = 'ok'; enabled = $true })
        $databases = [ordered]@{ sqlTde = $rows; sqlTdeMeasured = $true }
        if ($FlagPresent) {
            $databases['sqlTdeComplete'] = $Complete
            $databases['sqlTdeReason'] = if ($Complete) { $null } else { $script:Reason }
        }
        [pscustomobject]@{ domains = [pscustomobject]@{ databases = [pscustomobject]$databases }; _meta = [pscustomobject]@{ failedQueries = @() } }
    }
}

Describe 'completeGate holds back only the outcome that unread rows could overturn' {

    BeforeAll {
        function New-GatedRule {
            param([string] $Type, $Value, [string] $Query = '$.domains.databases.sqlTde[?(@.enabled == false)]')
            $assert = @{ type = $Type; gate = '$.domains.databases.sqlTdeMeasured'; completeGate = '$.domains.databases.sqlTdeComplete' }
            if ($null -ne $Value) { $assert.value = $Value }
            @{ id = 'T-1'; title = 'test'; severity = 'high'; query = $Query; remediation = 'r'; manual = $false; assert = $assert }
        }
        # `found` = rows the query matches. Query `enabled == false` for the violation shapes, `enabled == true` for the presence shapes.
        $script:ViolationQuery = '$.domains.databases.sqlTde[?(@.enabled == false)]'
        $script:PresenceQuery = '$.domains.databases.sqlTde[?(@.enabled == true)]'
    }

    It 'a "no violation" rule (<Type> <Value>) is <Status> with <Violations> violation(s) found and complete = <Complete>' -ForEach @(
        @{ Type = 'countEquals'; Value = 0; Violations = 0; Complete = $true; Status = 'Pass' }
        @{ Type = 'countEquals'; Value = 0; Violations = 0; Complete = $false; Status = 'NotAssessed' }
        @{ Type = 'countEquals'; Value = 0; Violations = 2; Complete = $true; Status = 'Fail' }
        @{ Type = 'countEquals'; Value = 0; Violations = 2; Complete = $false; Status = 'Fail' }
        @{ Type = 'notExists'; Value = $null; Violations = 0; Complete = $false; Status = 'NotAssessed' }
        @{ Type = 'notExists'; Value = $null; Violations = 1; Complete = $false; Status = 'Fail' }
        @{ Type = 'notExists'; Value = $null; Violations = 0; Complete = $true; Status = 'Pass' }
        @{ Type = 'countLessThan'; Value = 3; Violations = 1; Complete = $false; Status = 'NotAssessed' }
        @{ Type = 'countLessThan'; Value = 3; Violations = 5; Complete = $false; Status = 'Fail' }
        @{ Type = 'countLessThan'; Value = 3; Violations = 1; Complete = $true; Status = 'Pass' }
    ) {
        $finding = Invoke-OneRule -Rule (New-GatedRule -Type $Type -Value $Value -Query $script:ViolationQuery) -Collect (New-DatasetCollect -Complete $Complete -Violations $Violations)
        $finding.Status | Should -Be $Status
        if ($Status -eq 'NotAssessed') {
            $finding.NotAssessedReason | Should -Be $script:Reason
            $finding.NotAssessedCause | Should -Be 'Partial'
        }
        else { $finding.NotAssessedReason | Should -BeNullOrEmpty }
    }

    It 'a "needs a good row" rule (<Type>) is <Status> when it finds <Found> good row(s) and complete = <Complete>' -ForEach @(
        @{ Type = 'exists'; Value = $null; Found = 1; Complete = $false; Status = 'Pass' }
        @{ Type = 'exists'; Value = $null; Found = 0; Complete = $false; Status = 'NotAssessed' }
        @{ Type = 'exists'; Value = $null; Found = 0; Complete = $true; Status = 'Fail' }
        @{ Type = 'countGreaterThan'; Value = 0; Found = 1; Complete = $false; Status = 'Pass' }
        @{ Type = 'countGreaterThan'; Value = 0; Found = 0; Complete = $false; Status = 'NotAssessed' }
        @{ Type = 'countGreaterThan'; Value = 0; Found = 0; Complete = $true; Status = 'Fail' }
    ) {
        $collect = New-DatasetCollect -Complete $Complete
        $collect.domains.databases.sqlTde = @(if ($Found -gt 0) { [pscustomobject]@{ name = 'good'; enabled = $true } } else { [pscustomobject]@{ name = 'bad'; enabled = $false } })
        $finding = Invoke-OneRule -Rule (New-GatedRule -Type $Type -Value $Value -Query $script:PresenceQuery) -Collect $collect
        $finding.Status | Should -Be $Status
    }

    It 'an exact count (countEquals 2) cannot be proven either way from partial data' {
        $rule = New-GatedRule -Type 'countEquals' -Value 2 -Query $script:ViolationQuery
        (Invoke-OneRule -Rule $rule -Collect (New-DatasetCollect -Complete $false -Violations 2)).Status | Should -Be 'NotAssessed'
        (Invoke-OneRule -Rule $rule -Collect (New-DatasetCollect -Complete $false -Violations 1)).Status | Should -Be 'NotAssessed'
        (Invoke-OneRule -Rule $rule -Collect (New-DatasetCollect -Complete $true -Violations 2)).Status | Should -Be 'Pass'
    }

    It 'a percentage cannot be scored from partial data in any direction' {
        $rule = New-GatedRule -Type 'percentageAtLeast' -Value 50 -Query $script:PresenceQuery
        $rule.assert.denominatorQuery = '$.domains.databases.sqlTde[*]'
        (Invoke-OneRule -Rule $rule -Collect (New-DatasetCollect -Complete $false)).Status | Should -Be 'NotAssessed'
        (Invoke-OneRule -Rule $rule -Collect (New-DatasetCollect -Complete $true)).Status | Should -Be 'Pass'
    }

    It 'reads NotAssessed when the flag is absent altogether (a collect from before the flag existed)' {
        $finding = Invoke-OneRule -Rule (New-GatedRule -Type 'countEquals' -Value 0 -Query $script:ViolationQuery) -Collect (New-DatasetCollect -Complete $true -FlagPresent $false)
        $finding.Status | Should -Be 'NotAssessed'
        $finding.NotAssessedCause | Should -Be 'NotCollected'
    }

    It 'accepts a list: every listed flag must be open' {
        $rule = New-GatedRule -Type 'countEquals' -Value 0 -Query $script:ViolationQuery
        $rule.assert.completeGate = @('$.domains.databases.sqlTdeComplete', '$.domains.databases.otherComplete')
        $collect = New-DatasetCollect -Complete $true
        $collect.domains.databases | Add-Member -NotePropertyName otherComplete -NotePropertyValue $false
        $collect.domains.databases | Add-Member -NotePropertyName otherReason -NotePropertyValue 'Other was read for 1 of 2 parent(s); 1 failed and 0 could not be read.'
        $finding = Invoke-OneRule -Rule $rule -Collect $collect
        $finding.Status | Should -Be 'NotAssessed'
        $finding.NotAssessedReason | Should -Match '^Other was read for 1 of 2'
        $collect.domains.databases.otherComplete = $true
        (Invoke-OneRule -Rule $rule -Collect $collect).Status | Should -Be 'Pass'
    }

    It 'leaves a rule with no completeGate exactly as it was' {
        $rule = New-GatedRule -Type 'countEquals' -Value 0 -Query $script:ViolationQuery
        $rule.assert.Remove('completeGate')
        (Invoke-OneRule -Rule $rule -Collect (New-DatasetCollect -Complete $false)).Status | Should -Be 'Pass'
    }

    It 'gives a strict gate the same reasons: partial, not collected, nothing to assess' {
        $strict = @{ id = 'T-2'; title = 't'; severity = 'high'; query = '$.governance.policyAssignments[*]'; remediation = 'r'; manual = $false
            assert = @{ type = 'exists'; gate = '$.governance.policyAssignmentsAvailable' } }
        $collect = [pscustomobject]@{ governance = [pscustomobject]@{ policyAssignments = @(); policyAssignmentsAvailable = $false; policyAssignmentsReason = 'Policy assignments was read for 0 of 1 query scope(s); 1 did not answer.' } }
        $finding = Invoke-OneRule -Rule $strict -Collect $collect
        ($finding.Status, $finding.NotAssessedCause, $finding.NotAssessedReason) | Should -Be @('NotAssessed', 'Partial', 'Policy assignments was read for 0 of 1 query scope(s); 1 did not answer.')

        $collect.governance.policyAssignmentsReason = $null
        (Invoke-OneRule -Rule $strict -Collect $collect).NotAssessedCause | Should -Be 'NotCollected'

        $none = @{ id = 'T-3'; title = 't'; severity = 'high'; query = '$.compute.virtualMachines[*]'; remediation = 'r'; manual = $false
            assert = @{ type = 'countEquals'; value = 0; gate = '$.compute.virtualMachines[*]' } }
        $noneFinding = Invoke-OneRule -Rule $none -Collect ([pscustomobject]@{ compute = [pscustomobject]@{ virtualMachines = @() } })
        ($noneFinding.Status, $noneFinding.NotAssessedCause) | Should -Be @('NotAssessed', 'NoData')
    }

    It 'every finding carries the same schema, whatever its status' {
        $manual = @{ id = 'T-4'; title = 't'; severity = 'low'; query = $null; remediation = 'r'; manual = $true; assert = @{ type = 'manual' } }
        $finding = Invoke-OneRule -Rule $manual -Collect (New-DatasetCollect -Complete $true)
        $finding.PSObject.Properties.Name | Should -Contain 'NotAssessedReason'
        $finding.PSObject.Properties.Name | Should -Contain 'NotAssessedCause'
        $finding.NotAssessedReason | Should -BeNullOrEmpty
    }
}

Describe 'a failed typed Resource Graph query makes the rules that read it NotAssessed' {

    BeforeAll {
        $script:FailedReason = "The Resource Graph query for 'sqlDefenderPricing' did not answer for 1 of 1 query scope(s); the dataset is empty or partial, not clean. Checks that read it are Not assessed."
        function New-QueryCollect {
            param([bool] $Failed)
            $failedQueries = @(if ($Failed) { [pscustomobject]@{ Key = 'sqlDefenderPricing'; Paths = @('domains.databases.sqlDefenderPricing'); Asked = 1; Failed = 1; Reason = $script:FailedReason } })
            [pscustomobject]@{
                domains = [pscustomobject]@{ databases = [pscustomobject]@{ sqlDefenderPricing = @(); sqlServers = @([pscustomobject]@{ name = 'srv' }) } }
                compute = [pscustomobject]@{ virtualMachines = @() }
                _meta = [pscustomobject]@{ failedQueries = $failedQueries }
            }
        }
    }

    It 'turns a rule that would FAIL on the empty array into NotAssessed, with the query reason' {
        $rule = @{ id = 'T-5'; title = 't'; severity = 'high'; query = '$.domains.databases.sqlDefenderPricing[?(@.pricingTier == ''Standard'')]'; remediation = 'r'; manual = $false; assert = @{ type = 'exists' } }
        (Invoke-OneRule -Rule $rule -Collect (New-QueryCollect -Failed $false)).Status | Should -Be 'Fail' -Because 'the query answered: no plan is on the Standard tier'
        $finding = Invoke-OneRule -Rule $rule -Collect (New-QueryCollect -Failed $true)
        $finding.Status | Should -Be 'NotAssessed'
        $finding.NotAssessedCause | Should -Be 'Partial'
        $finding.NotAssessedReason | Should -Be $script:FailedReason
    }

    It 'turns a rule that would PASS on the empty array into NotAssessed' {
        $rule = @{ id = 'T-6'; title = 't'; severity = 'high'; query = '$.domains.databases.sqlDefenderPricing[*]'; remediation = 'r'; manual = $false; assert = @{ type = 'countEquals'; value = 0 } }
        (Invoke-OneRule -Rule $rule -Collect (New-QueryCollect -Failed $false)).Status | Should -Be 'Pass'
        (Invoke-OneRule -Rule $rule -Collect (New-QueryCollect -Failed $true)).Status | Should -Be 'NotAssessed'
    }

    It 'follows the dataset through a join and a denominator' {
        $join = @{ id = 'T-7'; title = 't'; severity = 'high'; remediation = 'r'; manual = $false; assert = @{ type = 'countEquals'; value = 0 }
            join = @{ left = '$.domains.databases.sqlServers[*]'; leftKey = 'name'; right = '$.domains.databases.sqlDefenderPricing[*]'; rightKey = 'name'; mode = 'leftOnly' } }
        (Invoke-OneRule -Rule $join -Collect (New-QueryCollect -Failed $true)).Status | Should -Be 'NotAssessed'

        $percent = @{ id = 'T-8'; title = 't'; severity = 'high'; remediation = 'r'; manual = $false
            query = '$.domains.databases.sqlServers[*]'; assert = @{ type = 'percentageAtLeast'; value = 50; denominatorQuery = '$.domains.databases.sqlDefenderPricing[*]' } }
        (Invoke-OneRule -Rule $percent -Collect (New-QueryCollect -Failed $true)).Status | Should -Be 'NotAssessed'
    }

    It 'leaves a rule on another dataset alone' {
        $rule = @{ id = 'T-9'; title = 't'; severity = 'high'; query = '$.compute.virtualMachines[*]'; remediation = 'r'; manual = $false; assert = @{ type = 'countEquals'; value = 0 } }
        (Invoke-OneRule -Rule $rule -Collect (New-QueryCollect -Failed $true)).Status | Should -Be 'Pass'
    }

    It 'reads each dataset path out of the rule: filters, wildcards and bracketed name lists' {
        $paths = & $script:Module {
            [pscustomobject]@{
                Filter   = @(Get-ScoutRuleRootPath -Path '$.domains.databases.sqlDefenderPricing[?(@.a == 1)]')
                Wildcard = @(Get-ScoutRuleRootPath -Path '$.networking.virtualNetworks[*]')
                Plain    = @(Get-ScoutRuleRootPath -Path '$.subscriptions')
                Names    = @(Get-ScoutRuleRootPath -Path '$.domains.databases[''redisCaches'',''redisEnterpriseDatabases''][?(@.x == 1)]')
                Nothing  = @(Get-ScoutRuleRootPath -Path '')
            }
        }
        $paths.Filter | Should -Be @('domains.databases.sqlDefenderPricing')
        $paths.Wildcard | Should -Be @('networking.virtualNetworks')
        $paths.Plain | Should -Be @('subscriptions')
        $paths.Names | Should -Be @('domains.databases.redisCaches', 'domains.databases.redisEnterpriseDatabases')
        @($paths.Nothing).Count | Should -Be 0
    }
}

Describe 'the shipped rule files use the mechanism wherever a dataset can be partly read' {

    BeforeAll {
        $script:Rules = @(
            foreach ($file in Get-ChildItem (Join-Path $script:Root 'src/assess/rules') -Filter *.yaml) {
                $document = Get-Content -Raw $file.FullName | ConvertFrom-Yaml
                foreach ($rule in @($document.rules)) {
                    if ($rule.assert -and [string]$rule.assert.type -ne 'manual' -and -not $rule.manual) {
                        [pscustomobject]@{ File = $file.Name; Id = [string]$rule.id; Query = [string]$rule.query; Assert = $rule.assert
                            Gates = @($rule.assert.gate | Where-Object { $_ } | ForEach-Object { [string]$_ })
                            Complete = @($rule.assert.completeGate | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
                    }
                }
            }
        )
    }

    It 'every automated rule that gates on a swept dataset also needs it COMPLETE' {
        $offenders = @(
            foreach ($rule in $script:Rules) {
                foreach ($gate in $rule.Gates) {
                    if ($gate -match '^(?<flag>\$\.(?:domains\.\w+|opsPosture)\.\w+)Measured$') {
                        $needed = $Matches['flag'] + 'Complete'
                        if ($rule.Complete -notcontains $needed) { "$($rule.File) $($rule.Id) needs $needed" }
                    }
                    elseif ($gate -match '^\$\.opsPosture\.diagnosticCoverage\[\?\((?<inner>.*)\)\]$') {
                        $needed = '$.opsPosture.diagnosticCoverage[?(' + $Matches['inner'] + ' && @.complete == true)]'
                        if ($rule.Complete -notcontains $needed) { "$($rule.File) $($rule.Id) needs the per-type complete row" }
                    }
                }
            }
        )
        $offenders -join "`n" | Should -BeNullOrEmpty -Because 'a Measured gate only proves one read answered'
    }

    It 'every automated rule that reads Defender plans, or the Advisor score, needs the dataset complete' {
        $offenders = @(
            foreach ($rule in $script:Rules) {
                if ($rule.Query -like '$.security.defenderPlans*' -and $rule.Complete -notcontains '$.security.defenderPlansComplete') { "$($rule.File) $($rule.Id)" }
                if ($rule.Query -like '$.management.advisorScores*' -and $rule.Complete -notcontains '$.management.advisorScoresComplete') { "$($rule.File) $($rule.Id)" }
            }
        )
        $offenders -join "`n" | Should -BeNullOrEmpty
    }

    It 'every governance availability gate is the all-or-nothing flag, not a row count' {
        $governanceGates = @($script:Rules | ForEach-Object { $_.Gates } | Where-Object { $_ -like '$.governance.*Available' } | Sort-Object -Unique)
        $governanceGates | Should -Be @(
            '$.governance.budgetsAvailable', '$.governance.managementGroupsAvailable', '$.governance.pimEligibilityAvailable',
            '$.governance.policyAssignmentsAvailable', '$.governance.resourceLocksAvailable', '$.governance.roleAssignmentsAvailable')
    }

    It 'every completeGate flag the rules name is a boolean the collect carries, with a Reason beside it' {
        $flagPaths = @($script:Rules | ForEach-Object { $_.Complete } | Where-Object { $_ -match 'Complete$' } | Sort-Object -Unique)
        $flagPaths.Count | Should -BeGreaterThan 15

        $collect = & $script:Module {
            Mock Get-ScoutRawInventory { [pscustomobject]@{ Resources = @(); ResourceContainers = @(); Advisories = @(); Security = @(); Retirements = @(); ApiResources = @(); Governance = $null; CollectionHealth = @(); SourceOperations = @() } }
            Mock Get-AzSubscription { @() }
            Mock Get-ScoutDefenderPlanSweep { @() }
            Mock Get-ScoutExternalIdentitiesPolicy { [pscustomobject]@{ Collected = $false } }
            Mock Get-ScoutConditionalAccessPosture { $null }
            function global:Search-AzGraph { param([Parameter(ValueFromRemainingArguments)] $Rest) $null = $Rest; @() }
            try { Invoke-Collect -TenantID 'tenant-x' -WarningAction SilentlyContinue }
            finally { Remove-Item function:global:Search-AzGraph -ErrorAction SilentlyContinue }
        }
        $json = $collect | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100
        $missing = [System.Collections.Generic.List[string]]::new()
        foreach ($path in $flagPaths) {
            $node = $json
            foreach ($segment in ($path -replace '^\$\.', '' -split '\.')) {
                $node = if ($null -ne $node -and $node.PSObject.Properties[$segment]) { $node.$segment } else { $null }
            }
            if ($node -isnot [bool]) { $missing.Add("$path is not a boolean in collect.json") }
            $reasonPath = $path -replace 'Complete$', 'Reason'
            $reasonNode = $json
            foreach ($segment in ($reasonPath -replace '^\$\.', '' -split '\.')) {
                $reasonNode = if ($null -ne $reasonNode -and $reasonNode.PSObject.Properties[$segment]) { $reasonNode.$segment } else { '<absent>' }
            }
            if ($reasonNode -is [string] -and $reasonNode -eq '<absent>') { $missing.Add("$reasonPath is absent") }
        }
        $missing -join "`n" | Should -BeNullOrEmpty
    }
}

Describe 'real rules, real YAML: partial data never Pass-es' {

    BeforeAll {
        function Get-Finding { param($Findings, [string] $Id) @($Findings | Where-Object { $_.Id -eq $Id })[0] }
        function New-DatabaseCollect {
            param([bool] $TdeComplete, [int] $TdeViolations = 0, [bool] $PricingFailed = $false)
            $tde = @(if ($TdeViolations -gt 0) { 1..$TdeViolations | ForEach-Object { [pscustomobject]@{ sqlServerId = 'x'; name = "db$_"; enabled = $false } } }) + @([pscustomobject]@{ name = 'fine'; enabled = $true })
            [pscustomobject]@{
                domains = [pscustomobject]@{ databases = [pscustomobject]@{
                        sqlTde = $tde; sqlTdeMeasured = $true; sqlTdeComplete = $TdeComplete
                        sqlTdeReason = if ($TdeComplete) { $null } else { 'SqlDatabaseTde was read for 37 of 40 parent(s); 3 failed and 0 could not be read.' }
                        sqlDefenderPricing = @()
                    } }
                _meta = [pscustomobject]@{ failedQueries = @(if ($PricingFailed) { [pscustomobject]@{ Key = 'sqlDefenderPricing'; Paths = @('domains.databases.sqlDefenderPricing'); Reason = "The Resource Graph query for 'sqlDefenderPricing' did not answer for 1 of 1 query scope(s)." } }) }
            }
        }
    }

    It 'CAF-DB-03: Pass when every database answered, NotAssessed with the reason when 3 of 40 did not, Fail when a violation was found' {
        (Get-Finding (Invoke-RuleFile 'caf.databases' (New-DatabaseCollect -TdeComplete $true)) 'CAF-DB-03').Status | Should -Be 'Pass'

        $partial = Get-Finding (Invoke-RuleFile 'caf.databases' (New-DatabaseCollect -TdeComplete $false)) 'CAF-DB-03'
        $partial.Status | Should -Be 'NotAssessed'
        $partial.NotAssessedReason | Should -Match '37 of 40'
        $partial.NotAssessedReason | Should -Match '3 failed'

        $violation = Get-Finding (Invoke-RuleFile 'caf.databases' (New-DatabaseCollect -TdeComplete $false -TdeViolations 2)) 'CAF-DB-03'
        $violation.Status | Should -Be 'Fail' -Because 'two databases without TDE are a fact whatever else could not be read'
        $violation.EvidenceCount | Should -Be 2
    }

    It 'CAF-DB-04: a failed sqlDefenderPricing query reads NotAssessed, an answered empty one still Fails' {
        (Get-Finding (Invoke-RuleFile 'caf.databases' (New-DatabaseCollect -TdeComplete $true)) 'CAF-DB-04').Status | Should -Be 'Fail'
        $failed = Get-Finding (Invoke-RuleFile 'caf.databases' (New-DatabaseCollect -TdeComplete $true -PricingFailed $true)) 'CAF-DB-04'
        $failed.Status | Should -Be 'NotAssessed'
        $failed.NotAssessedReason | Should -Match 'sqlDefenderPricing'
    }

    It 'governance: policy-assignment rules read NotAssessed with the collector reason when a read did not answer' {
        $collect = [pscustomobject]@{
            governance = [pscustomobject]@{
                policyAssignments = @([pscustomobject]@{ name = 'p1'; properties = [pscustomobject]@{ enforcementMode = 'Default' } })
                policyAssignmentsAvailable = $false
                policyAssignmentsReason = 'Policy assignments was read for 0 of 1 query scope(s); 1 did not answer.'
                resourceLocks = @(); resourceLocksAvailable = $true; resourceLocksReason = $null
            }
        }
        $findings = Invoke-RuleFile 'caf.governance' $collect
        foreach ($id in 'CAF-GOV-01', 'CAF-GOV-02', 'CAF-GOV-04') {
            $finding = Get-Finding $findings $id
            $finding.Status | Should -Be 'NotAssessed' -Because "$id reads the policy assignments, which were not read in full"
            $finding.NotAssessedReason | Should -Match '0 of 1 query scope'
        }
        (Get-Finding $findings 'CAF-GOV-03').Status | Should -Be 'Fail' -Because 'the locks were read in full and there are none'

        $collect.governance.policyAssignmentsAvailable = $true
        $collect.governance.policyAssignmentsReason = $null
        (Get-Finding (Invoke-RuleFile 'caf.governance' $collect) 'CAF-GOV-01').Status | Should -Be 'Pass'
    }

    It 'Advisor score: a failed subscription read cannot Pass ADVISOR-SC-01, a low score found still Fails' {
        function New-ScoreCollect {
            param([bool] $Complete, [double] $Score)
            [pscustomobject]@{
                management = [pscustomobject]@{
                    advisorScores = @([pscustomobject]@{ name = 'Cost'; subscriptionId = 's1'; lastRefreshedScore = $Score })
                    advisorScoresComplete = $Complete
                    advisorScoresReason = if ($Complete) { $null } else { 'AdvisorScore was read for 1 of 2 parent(s); 1 failed and 0 could not be read.' }
                }
                _meta = [pscustomobject]@{ failedQueries = @() }
            }
        }
        (Get-Finding (Invoke-RuleFile 'advisor.recommendations' (New-ScoreCollect -Complete $true -Score 90)) 'ADVISOR-SC-01').Status | Should -Be 'Pass'
        $partial = Get-Finding (Invoke-RuleFile 'advisor.recommendations' (New-ScoreCollect -Complete $false -Score 90)) 'ADVISOR-SC-01'
        $partial.Status | Should -Be 'NotAssessed'
        $partial.NotAssessedReason | Should -Match '1 of 2'
        (Get-Finding (Invoke-RuleFile 'advisor.recommendations' (New-ScoreCollect -Complete $false -Score 40)) 'ADVISOR-SC-01').Status | Should -Be 'Fail'
    }

    It 'diagnostic coverage is gated per type: an incomplete vault read does not hold back the storage rule' {
        function New-CoverageCollect {
            param([bool] $StorageComplete, [bool] $VaultComplete)
            [pscustomobject]@{
                opsPosture = [pscustomobject]@{
                    diagnosticCoverageMeasured = $true; diagnosticCoverageComplete = ($StorageComplete -and $VaultComplete)
                    diagnosticCoverageReason = 'ResourceDiagnosticSettings was read for 2 of 3 resource(s); 1 could not be read.'
                    diagnosticCoverage = @(
                        [pscustomobject]@{ type = 'microsoft.storage/storageaccounts'; total = 5; withDiag = 5; coveragePct = 100; asked = 5; unread = 0; complete = $StorageComplete }
                        [pscustomobject]@{ type = 'microsoft.keyvault/vaults'; total = 3; withDiag = 3; coveragePct = 100; asked = 4; unread = 1; complete = $VaultComplete }
                    )
                }
                _meta = [pscustomobject]@{ failedQueries = @() }
            }
        }
        $storageRule = 'WAF-DATA-BLOB-12'
        (Get-Finding (Invoke-RuleFile 'waf.dataservices' (New-CoverageCollect -StorageComplete $true -VaultComplete $false)) $storageRule).Status |
            Should -Be 'Pass' -Because 'every storage account answered'
        $held = Get-Finding (Invoke-RuleFile 'waf.dataservices' (New-CoverageCollect -StorageComplete $false -VaultComplete $true)) $storageRule
        $held.Status | Should -Be 'NotAssessed'
        $held.NotAssessedCause | Should -Be 'Partial' -Because 'the per-type row exists but is incomplete: that is a partial read, not "nothing to assess"'
        $held.NotAssessedReason | Should -Match '2 of 3 resource'
        # a rule across every type needs every type complete
        (Get-Finding (Invoke-RuleFile 'caf.management' (New-CoverageCollect -StorageComplete $true -VaultComplete $false)) 'CAF-MGT-05').Status |
            Should -Be 'NotAssessed'
        (Get-Finding (Invoke-RuleFile 'caf.management' (New-CoverageCollect -StorageComplete $true -VaultComplete $true)) 'CAF-MGT-05').Status |
            Should -Be 'Pass'
    }

    It 'Defender plans: "no plan on Standard" cannot Fail on a partial read, a plan found still Passes' {
        function New-PlanCollect {
            param([bool] $Complete, [bool] $HasStandard)
            [pscustomobject]@{
                security = [pscustomobject]@{
                    defenderPlans = @([pscustomobject]@{ name = 'VirtualMachines'; subscriptionId = 's1'; properties = [pscustomobject]@{ pricingTier = $(if ($HasStandard) { 'Standard' } else { 'Free' }) } })
                    defenderPlansComplete = $Complete
                    defenderPlansReason = if ($Complete) { $null } else { 'Defender plans was read for 2 of 3 subscription(s); 1 did not answer.' }
                }
                _meta = [pscustomobject]@{ failedQueries = @() }
            }
        }
        (Get-Finding (Invoke-RuleFile 'caf.security' (New-PlanCollect -Complete $true -HasStandard $false)) 'CAF-SEC-02').Status | Should -Be 'Fail'
        (Get-Finding (Invoke-RuleFile 'caf.security' (New-PlanCollect -Complete $false -HasStandard $false)) 'CAF-SEC-02').Status | Should -Be 'NotAssessed'
        (Get-Finding (Invoke-RuleFile 'caf.security' (New-PlanCollect -Complete $false -HasStandard $true)) 'CAF-SEC-02').Status | Should -Be 'Pass'
    }
}

Describe 'the React report says which dataset was partial and how many scopes failed' {

    BeforeAll {
        . (Join-Path $script:Root 'src/assess/engine/Get-Score.ps1')
        . (Join-Path $script:Root 'src/report/renderers/Export-React.ps1')
        $script:PartialReason = 'SqlDatabaseTde was read for 37 of 40 parent(s); 3 failed and 0 could not be read.'
        $finding = [pscustomobject]@{
            Id = 'CAF-DB-03'; Title = 'TDE is enabled'; Framework = 'CAF'; Area = 'Databases'; Severity = 'high'; Status = 'NotAssessed'
            EvidenceCount = 0; Evidence = @(); Remediation = 'Enable TDE.'; Manual = $false; AreaWeight = 1.0
            NotAssessedReason = $script:PartialReason; NotAssessedCause = 'Partial'
        } | Add-Member -NotePropertyName Assessment -NotePropertyValue 'CAF: Databases' -PassThru
        $collect = [pscustomobject]@{
            _meta = [pscustomobject]@{
                scope = 'All'
                collectionHealth = @([pscustomobject]@{
                        Dataset = 'SqlDatabaseTde'; Source = 'Data completeness'; Operation = 'Read every scope'; Status = 'Partial'
                        Reason = $script:PartialReason; ScopesAsked = 40; ScopesAnswered = 37; ScopesFailed = 3
                    })
            }
            subscriptions = @([pscustomobject]@{ id = 'sub-1'; name = 'one'; state = 'Enabled' })
            governance = [pscustomobject]@{ managementGroups = @() }
        }
        $out = Join-Path $TestDrive 'react-partial'
        $null = Export-React -Findings (Get-Score -Findings @($finding)) -Collect $collect -OutputPath $out
        $script:Html = Get-Content -Raw (Join-Path $out 'report-react.html')
        $start = $script:Html.IndexOf('window.__SCOUT_DATA__ = ') + 'window.__SCOUT_DATA__ = '.Length
        $end = $script:Html.IndexOf('</script>', $start)
        $script:Payload = $script:Html.Substring($start, $end - $start).Trim().TrimEnd(';') | ConvertFrom-Json -Depth 100 -AsHashtable
    }

    It 'puts the reason and its cause on the finding' {
        $found = @($script:Payload.assessments | ForEach-Object { $_.findings } | Where-Object { $_.ruleId -eq 'CAF-DB-03' })
        $found.Count | Should -Be 1
        $found[0].notAssessedReason | Should -Be $script:PartialReason
        $found[0].notAssessedCause | Should -Be 'Partial'
    }

    It 'puts the partial dataset and its scope counts in collection health' {
        $row = @($script:Payload.meta.collectionHealth | Where-Object { $_.Dataset -eq 'SqlDatabaseTde' })
        $row.Count | Should -Be 1
        $row[0].Status | Should -Be 'Partial'
        ($row[0].ScopesAsked, $row[0].ScopesAnswered, $row[0].ScopesFailed) | Should -Be @(40, 37, 3)
    }

    It 'the page renders both: a Not-assessed line per finding and a Scopes column with a held-back summary' {
        $script:Html | Should -Match 'Why it was not assessed'
        $script:Html | Should -Match 'answered</'
        $script:Html | Should -Match 'Held back because'
        $script:Html | Should -Match 'read in part'
        $script:Html | Should -Match "'notAssessedReason'"
    }

    It 'the report script still parses' -Skip:(-not (Get-Command node -ErrorAction SilentlyContinue)) {
        $scripts = [regex]::Matches($script:Html, '(?s)<script(?<attrs>[^>]*)>(?<body>.*?)</script>') |
            Where-Object { $_.Groups['attrs'].Value -notmatch 'type="application/(json|ld\+json)"' -and $_.Groups['body'].Value.Length -gt 1000 }
        $scripts.Count | Should -BeGreaterThan 0
        $index = 0
        foreach ($script in $scripts) {
            $index++
            $file = Join-Path $TestDrive "report-script-$index.js"
            Set-Content -LiteralPath $file -Value $script.Groups['body'].Value -Encoding utf8
            $null = & node --check $file 2>&1
            $LASTEXITCODE | Should -Be 0 -Because "inline script $index of the React report must parse"
        }
    }
}

Describe 'drift compares a run with the previous run of the same tenant' {

    BeforeAll {
        . (Join-Path $script:Root 'src/assess/engine/Get-Score.ps1')
        . (Join-Path $script:Root 'src/report/Get-ScoutDrift.ps1')
        function New-DriftScored {
            param([string] $Status)
            Get-Score -Findings @([pscustomobject]@{
                    Id = 'f1'; Title = 't'; Framework = 'CAF'; Area = 'A'; Severity = 'high'; Status = $Status; EvidenceCount = 0
                    Evidence = @(); Remediation = 'r'; Manual = $false; AreaWeight = 1.0
                })
        }
    }

    It 'never compares two tenants that share one history folder' {
        $history = Join-Path $TestDrive 'history-two-tenants'
        $null = Get-ScoutDrift -Findings (New-DriftScored 'Pass') -HistoryPath $history -RunId 'a/run1' -ScopeId 'tenant-a'
        $null = Get-ScoutDrift -Findings (New-DriftScored 'Fail') -HistoryPath $history -RunId 'b/run1' -ScopeId 'tenant-b'
        $second = Get-ScoutDrift -Findings (New-DriftScored 'Fail') -HistoryPath $history -RunId 'a/run2' -ScopeId 'tenant-a'
        $second.IsBaseline | Should -BeFalse
        $second.PreviousRunId | Should -Be 'a/run1' -Because 'the previous run of the SAME tenant, not the run recorded just before it'
        @($second.Findings | Where-Object Id -eq 'f1')[0].Drift | Should -Be 'Regressed'

        $other = Get-ScoutDrift -Findings (New-DriftScored 'Pass') -HistoryPath $history -RunId 'b/run2' -ScopeId 'tenant-b'
        $other.PreviousRunId | Should -Be 'b/run1'
    }

    It 'a tenant with no earlier run of its own is a baseline, however many other tenants are in the history' {
        $history = Join-Path $TestDrive 'history-baseline'
        $null = Get-ScoutDrift -Findings (New-DriftScored 'Pass') -HistoryPath $history -RunId 'a/run1' -ScopeId 'tenant-a'
        (Get-ScoutDrift -Findings (New-DriftScored 'Pass') -HistoryPath $history -RunId 'c/run1' -ScopeId 'tenant-c').IsBaseline | Should -BeTrue
    }

    It 'still compares records written before the scope existed, and any run when no scope is given' {
        $history = Join-Path $TestDrive 'history-legacy'
        $null = Get-ScoutDrift -Findings (New-DriftScored 'Pass') -HistoryPath $history -RunId 'old'
        (Get-ScoutDrift -Findings (New-DriftScored 'Fail') -HistoryPath $history -RunId 'new' -ScopeId 'tenant-a').PreviousRunId | Should -Be 'old'
        (Get-ScoutDrift -Findings (New-DriftScored 'Fail') -HistoryPath $history -RunId 'newer').IsBaseline | Should -BeFalse
    }

    It 'two combined-style runs through the assessment core compare, and one tenant never sees another' {
        $fixture = Join-Path $script:Root 'tests/datadump/sample-collect.json'
        $history = Join-Path $TestDrive 'core-history'
        $tenants = 'tenant-a', 'tenant-a', 'tenant-b'
        $index = 0
        foreach ($tenant in $tenants) {
            $index++
            $runFolder = Join-Path $TestDrive "core-runs/run-$index"
            $null = & $script:Module {
                param($Fixture, $Out, $History, $Tenant)
                Invoke-ScoutAssessmentCore -Assessment 'CAF: Azure Landing Zone' -FromCollect $Fixture -OutputFormat Json -OutputPath $Out -HistoryPath $History -TenantID $Tenant
            } $fixture $runFolder $history $tenant
        }
        $records = @(Get-Content -LiteralPath (Join-Path $history 'findings-history.json') -Raw | ConvertFrom-Json)
        $records.Count | Should -Be 3
        @($records | Where-Object ScopeId -eq 'tenant-a').Count | Should -Be 2
        @($records | Where-Object ScopeId -eq 'tenant-b').Count | Should -Be 1
    }

    It 'the combined run hands the assessment the same shared history an assessment-only run uses' {
        $source = Get-Content -Raw (Join-Path $script:Root 'src/Invoke-AzureScout.ps1')
        $source | Should -Match "\`$deferredAssessArgs\.HistoryPath = Join-Path \(\[string\]\`$ReportingPath\['BasePath'\]\) '\.scout-history'"
        $source | Should -Match "\`$assessArgs\.HistoryPath = Join-Path \`$standaloneReportPath\.BasePath '\.scout-history'"
        $core = Get-Content -Raw (Join-Path $script:Root 'src/Invoke-ScoutAssessmentCore.ps1')
        $core | Should -Match '-RunId \$driftRunId -ScopeId \$TenantID'
    }
}
