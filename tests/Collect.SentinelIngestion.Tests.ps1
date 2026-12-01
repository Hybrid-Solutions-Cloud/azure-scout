#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Sentinel ingestion evidence' {
    BeforeAll {
        . "$PSScriptRoot/../src/collect/Get-ScoutArmChildResource.ps1"
        function global:Invoke-AzRestMethod { throw 'ARM should not be called by this dataset' }
        function global:Invoke-WebRequest { throw 'No direct web request should be made by this dataset' }
    }
    AfterAll {
        foreach ($name in 'Get-AzContext','Get-AzEnvironment','Invoke-AzRestMethod','Invoke-WebRequest','Get-AzAccessToken','Invoke-RestMethod') {
            Remove-Item "function:global:$name" -ErrorAction SilentlyContinue
        }
    }
    BeforeEach {
        $script:parent = [pscustomobject]@{
            id='/subscriptions/sub/resourceGroups/rg/providers/Microsoft.OperationalInsights/workspaces/law'
            type='microsoft.operationalinsights/workspaces'; name='law'; subscriptionId='sub'; resourceGroup='rg'; location='eastus'
            properties=[pscustomobject]@{customerId='workspace-guid'}
        }
        function global:Get-AzAccessToken { param($ResourceUrl,[switch]$AsSecureString,$ErrorAction) $null=$ResourceUrl,$AsSecureString,$ErrorAction; [pscustomobject]@{Token=[securestring]::new()} }
        function global:Invoke-RestMethod {
            param($Uri,$Method,$Authentication,$Token,$ContentType,$Body,$TimeoutSec,$ErrorAction)
            $null=$Uri,$Method,$Authentication,$Token,$ContentType,$Body,$TimeoutSec,$ErrorAction
            '{"tables":[{"columns":[{"name":"TableName"},{"name":"LastRecord"},{"name":"Count"}],"rows":[["SigninLogs","2026-08-15T00:00:00Z",42]]}]}' | ConvertFrom-Json
        }
    }

    It 'retains query results and exact authentication and query operations' {
        $operations=[System.Collections.Generic.List[object]]::new();$health=[System.Collections.Generic.List[object]]::new()
        $rows=@(Get-ScoutArmChildResource -Resources @($script:parent) -Dataset SentinelIngestion -SourceOperations $operations -CollectionHealth $health)
        $rows.Count | Should -Be 1
        $rows[0].TableName | Should -Be 'SigninLogs'
        @($operations | Where-Object Operation -eq 'Acquire Log Analytics query token').Status | Should -Be 'Success'
        @($operations | Where-Object Operation -eq 'POST query')[0].Count | Should -Be 1
        $rows[0].AZSC.Source | Should -Be 'Azure Monitor Logs Query API'
    }

    It 'uses an internal source column and preserves the exported TableName field' {
        Mock Invoke-RestMethod {
            param($Body)
            $query = ($Body | ConvertFrom-Json).query
            $query | Should -Match 'withsource=__AzureScoutIngestionSourceTable'
            $query | Should -Match 'by TableName=__AzureScoutIngestionSourceTable'
            $query | Should -Not -Match 'withsource=TableName'
            [pscustomobject]@{ tables = @() }
        }
        $null = Get-ScoutArmChildResource -Resources @($script:parent) -Dataset SentinelIngestion
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly
    }

    It 'records token failures without pretending that an empty query succeeded' {
        function global:Get-AzAccessToken { throw '403 token denied' }
        $operations=[System.Collections.Generic.List[object]]::new();$health=[System.Collections.Generic.List[object]]::new()
        $rows=@(Get-ScoutArmChildResource -Resources @($script:parent) -Dataset SentinelIngestion -SourceOperations $operations -CollectionHealth $health)
        $rows.Count | Should -Be 0
        $operations[0].Status | Should -Be 'Unavailable'
        $operations[0].Reason | Should -Match '403'
        $health[0].Status | Should -Be 'Unavailable'
    }

    It 'records a 403 on the workspace query as not assessed with the permission to grant, as a warning not an error (#110)' {
        function global:Invoke-RestMethod {
            param($Uri,$Method,$Authentication,$Token,$ContentType,$Body,$TimeoutSec,$ErrorAction)
            $null=$Uri,$Method,$Authentication,$Token,$ContentType,$Body,$TimeoutSec,$ErrorAction
            $ex = [System.InvalidOperationException]::new('Response status code does not indicate success: 403 (Forbidden).')
            $ex.Data['StatusCode'] = 403
            throw $ex
        }
        $script:IngestionLog = [System.Collections.Generic.List[string]]::new()
        function Write-AZSCLog { param($Level, $Message) $script:IngestionLog.Add("$Level $Message") }
        $operations=[System.Collections.Generic.List[object]]::new();$health=[System.Collections.Generic.List[object]]::new()
        $rows=@(Get-ScoutArmChildResource -Resources @($script:parent) -Dataset SentinelIngestion -SourceOperations $operations -CollectionHealth $health)
        $rows.Count | Should -Be 0
        $health[0].Status | Should -Be 'NotAssessed'
        $health[0].Reason | Should -Match 'Log Analytics Reader'
        @($operations | Where-Object Operation -eq 'POST query')[0].Status | Should -Be 'NotAssessed'
        @($script:IngestionLog | Where-Object { $_ -like 'ERROR *' }).Count | Should -Be 0
        @($script:IngestionLog | Where-Object { $_ -like 'WARN Sentinel ingestion query*' }).Count | Should -Be 1
    }

    It 'records a workspace without a query id as unavailable' {
        $script:parent.properties = [pscustomobject]@{}
        $operations=[System.Collections.Generic.List[object]]::new();$health=[System.Collections.Generic.List[object]]::new()
        $rows=@(Get-ScoutArmChildResource -Resources @($script:parent) -Dataset SentinelIngestion -SourceOperations $operations -CollectionHealth $health)
        $rows.Count | Should -Be 0
        @($operations | Where-Object Operation -eq 'POST query')[0].Status | Should -Be 'Unavailable'
        $health[0].Reason | Should -Match 'customerId'
    }
}
