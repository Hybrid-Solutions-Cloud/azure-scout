---
description: Common errors and solutions when running AzureScout.
---

# Troubleshooting

## Common Errors

| Error | Cause | Fix |
|-------|-------|-----|
| `Insufficient privileges to complete the operation` | Missing Microsoft Graph permission | Grant the required permission and perform admin consent. See [Permissions](./permissions.md). |
| `Authorization_RequestDenied` | Delegated permission not consented | Sign in with a Global Admin and consent to the required permissions. |
| `Resource provider not registered` / `[FAIL] Provider: ... NotRegistered` | Provider not enabled in subscription | **This is expected.** Not all providers need to be registered in every subscription — Azure only registers providers for services you actually use. The corresponding inventory modules are simply skipped. Only register a provider if you actually use that service and want it included in the report: `Register-AzResourceProvider -ProviderNamespace <namespace>`. See [Prerequisites](./prerequisites.md) for details. |
| `No match was found for the specified search criteria and module name` | Module not available in PSGallery or network restrictions | Install the module manually. See [Prerequisites](./prerequisites.md) for install commands. |
| `Get-AzSubscription returned 0 subscriptions` | Identity has no Reader role on any subscription | Assign `Reader` at the subscription or management group level. |
| `Connect-AzAccount: interactive login failed` | Running in a non-interactive session (CI/CD, SSH) | Use `-DeviceLogin`, SPN with secret, or SPN with certificate. See [Authentication](./authentication.md). |
| `Token acquisition failed for MSGraph` | Az.Accounts version too old or tenant configuration issue | Update `Az.Accounts` to latest: `Update-Module Az.Accounts -Force` |
| `Export-Excel: file is locked` during an internal compatibility test | A fixture from the held Excel renderer is open in another application; live runs do not emit Excel | Close the fixture and re-run the renderer test. |
| Management groups, custom roles, or policy definitions are absent from React/JSON | First check: is `Reader` assigned at the **tenant-root management group**, not just at individual subscriptions? Subscription-scoped `Reader` silently returns an empty hierarchy — no error. | Assign `Reader` at the tenant-root MG. Since v2.3.0 the login summary reports the visible management-group count at sign-in. If root-MG `Reader` is already in place and the data is still empty, that's worth reporting — whether `Management Group Reader` is genuinely additional beyond `Reader` is currently unresolved; see [Permissions](./permissions.md#arm-permissions). Do not reach for a broader role first. |
| A Graph-backed collector (e.g. `IdentityProviders`) is empty and nothing seems wrong with permissions | Some Graph queries are issued but consumed by no collector — Scout still probes them so the pre-flight can tell you they're unnecessary | Expected. The pre-flight prints `Warn ... queried but NO collector reads the result. Do not grant it.` for these — check `-PermissionAudit` / `Test-AZSCPermissions` output rather than granting more access. See [Permissions](./permissions.md#microsoft-graph-permissions). |
| `Get-AzAdvisorRecommendation_List: ... Expected '{' or '['. Was String: The.` | A defect in `Az.Advisor` 3.0.0, not in Scout. Azure returned a plain-text error sentence beginning "The …" — almost always `Microsoft.Advisor` not being registered on that subscription, or Advisor not having assessed it yet — and the generated cmdlet deserialises it as JSON regardless. | **Expected and handled since v3.3.2.** `Az.Advisor` is now only the fallback when the Resource Graph Advisor query cannot answer. Scout skips that subscription, names it, and carries on; the other subscriptions are unaffected and every Advisor-dependent finding is reported as *Not assessed* (the fallback is never treated as complete). To include it: `Register-AzResourceProvider -ProviderNamespace Microsoft.Advisor`. To omit Advisor entirely: `-SkipAdvisory`. Before v3.3.2 this aborted the Advisor sweep for the **whole tenant** and surfaced as a raw stack trace. |
| `[FAIL] Graph: IdentityRiskyUser.Read.All: DENIED` on a tenant that has consented to it | Identity Protection is an **Entra ID P2** feature. Without P2 the endpoint returns nothing no matter how much consent is granted. | **Not a permission problem — do not chase it.** Since v3.3.2 Scout reads `subscribedSkus` and reports `NOT LICENSED — requires Microsoft Entra ID P2` instead, and `Identity/RiskyUsers` is reported as *Not assessed*. Granting the permission does not populate it; only a P2 licence does. See [Permissions](./permissions.md#licence-tiers-what-a-permission-cannot-buy-you). |
| Cost data is empty despite `Reader` (and even `Cost Management Reader`) being assigned | Cost visibility is gated on a **billing setting**, not a role: EA "AO view charges" or MCA "Azure charges" | Have a billing administrator (Enterprise Administrator for EA, **Billing Profile Owner** for MCA) enable the setting. No Azure RBAC role change fixes this. See [Permissions](./permissions.md#arm-permissions). |
| Reports are not where a previous version left them | Run isolation (v2.3.0) | Each run now writes to its own folder under the base path. Use `-Force` for the old overwrite-in-place behaviour, or `-RunName` to control the folder name. See [Output Files & Formats](./output.md#run-isolation). |
| Output folders accumulating on disk | One folder per run, by design | `Clear-AZSCCacheFolder -OlderThan 30` prunes runs not written to in the last 30 days. |
| `No Azure DevOps organizations could be discovered` | Service principals have no profile to enumerate | Pass `-DevOpsOrganization 'contoso','fabrikam'`. See [Azure DevOps](../automation-guide/azure-devops.md). |
| `Could not acquire an Azure DevOps token` | Not signed in, or the sign-in cannot reach Azure DevOps | Run `Connect-AzAccount`, or pass `-DevOpsPat`. |
| ADO Service Connections data missing | Identity holds project read but not service connection read | Expected and handled — that slice is skipped and the rest still collects. Grant the scope to include it. |
| Runbook uploads fail with `blob already exists` | Module older than v2.3.0 | Upgrade. Uploads now pass `-Force`, so a second scheduled run overwrites rather than failing. See [Azure Automation Account](../automation-guide/automation.md). |
| A held Excel-renderer compatibility test reports `0x80040154 REGDB_E_CLASSNOTREG` | Obsolete module/test path attempted Excel COM | Upgrade the test target. The retained renderer uses EPPlus/ImportExcel; live React/JSON runs do not execute chart customization. |
| `The term 'Invoke-AzCostManagementQuery' is not recognized` | `Az.CostManagement` missing, and before v2.5.3 `-IncludeCosts` treated that as fatal | Upgrade. Since v2.5.3 the run continues without cost data and warns instead. To collect costs, `Install-Module Az.CostManagement -Scope CurrentUser`. |
| `The property '<name>' cannot be found on this object` during extraction | Module older than v2.5.3 | Upgrade. This was a StrictMode member-enumeration fault that fired whenever an Azure API returned an empty result for **every** subscription — see [Changelog](../project/changelog.md). |
| `KeyVaultSecrets` / `KeyVaultKeys metadata unavailable ... HTTP 403 ... Assign Key Vault Reader` | Module older than v3.18.0 listed secret and key metadata from inside each vault | Upgrade. Since v3.18.0 Scout never reads inside a Key Vault: vaults are inventoried from their Azure Resource Manager configuration only, so no Key Vault data-plane role is needed. |
| The Defender finding count drops between two runs although nothing changed | Defender for Cloud keeps a resource's assessments for some time after the resource is deleted. Before v3.18.0 Scout counted them. | Expected since v3.18.0. When the resource sweep is unfiltered, findings for top-level resources that no longer exist are dropped. Runs filtered by `-ResourceType` or tag keep every finding. |
| `StorageAccounts.BlobService failed ... invalid status code 'BadRequest'` | A `FileStorage` (files-only) account has no blob service and Azure answers 400 | Upgrade. Since v3.18.0 the blob lookup is skipped for that account kind and recorded as not supported. |
| Cost rows empty and the log says `SubscriptionCostDisabled` | The billing account does not allow cost data to be viewed for that subscription | Not a Scout or RBAC problem. Since v3.18.0 it is recorded as not applicable instead of a warning. See the cost row above. |
| `Graph ... auditLogs/signIns ... 504 Gateway Timeout` | Module older than v3.18.0 read 30 days of sign-ins in one request, which large tenants cannot answer within two minutes | Upgrade. Sign-ins are now read as five week-long windows at the same time, and a 504 is retried once instead of five times. |

## How long a scan takes

Measured on a nine-subscription tenant with about 3,400 resources and Entra, Defender, costs and
tags included (`-Scope All -Category All -SecurityCenter -IncludeCosts -IncludeTags`):

| Phase | Typical time | What it waits on |
|-------|--------------|------------------|
| Module import | 15 to 40 s | Loading the Az and Microsoft Graph modules Scout requires (about 10 s warm) |
| Permission pre-check | about 30 s | One resource-provider listing, role assignments per subscription, one-row Graph probes |
| Resource Graph and ARM child resources | about 40 s | Paged Resource Graph queries, then child-resource reads |
| Subscription security and policy | about 50 s | Defender assessments for every subscription read at the same time, then per-subscription Defender, diagnostic-setting and policy-state reads |
| Operational enrichment | about 65 s | Per-VM, per-storage-account and per-NIC lookups |
| ARM REST, tenant-wide and governance reads | about 80 s | Policy definitions and assignments, management groups, role assignments, budgets, locks |
| Entra ID | about 20 s | Directory datasets, then sign-ins as five concurrent week-long windows |
| Processing and React report | about 2.5 minutes | 300+ collectors, assessments and the report build |

That run took **8 minutes in total**. The same tenant took 2 hours 48 minutes on v3.17.1.
`scout-run.log` records every phase with its elapsed time (`Extraction subphase ...` lines), so a
slow run can be compared phase by phase against this table.

### Large tenants

Time grows with the number of resources Scout reads one by one (storage accounts, workspaces, VMs,
Arc machines, NICs), not with the number of subscriptions. On a 90-subscription tenant with about
550 storage accounts, 211 Log Analytics workspaces, 135 VMs, 352 Arc machines and 1,401 NICs, v3.18.21
spent over six hours collecting. From v3.18.22 those reads run eight at a time; see the
[changelog](../project/changelog.md). While a long run works, the progress line shows the step, a
done/total count and the elapsed time, and `scout-run.log` gets a `Progress: ...` line at every step.

**"Reading subscription details (i of N: …)" is not a second inventory.** Discovery from Resource
Graph is finished by then. This step reads per-subscription data Resource Graph does not hold:
Resource Health events, user-assigned identities, the Advisor score, reservation recommendations
and the policy compliance summary. Up to v3.18.23 the same line read
`Running API Inventory at: <subscription>`.

**After collection**, the run log times each step that turns the data into report sheets:
`Supplemental job <name> finished: rows=N; elapsed=...` for the diagram, Security Center, policy, Advisor and
subscription jobs, and `Collector <category>/<name>: status=...; rows=N; elapsed=...` for each collector. Sort
those lines by elapsed time to see where a long run spent it.

**"Collection gaps: N not read; N partly read; N not applicable or not assessed"** in the run log
summarises `collection-health.json`. Only *not read* is data Scout tried and failed to get. *Not
applicable or not assessed* is mostly by design: resource types Azure publishes no detail API for,
network interfaces whose VM is stopped, resources deleted after discovery, and reads that need a
permission Reader does not include. Up to v3.18.23 the same total was labelled "Unavailable datasets".

**A warning that a dataset "is not assessed" naming an Azure action** means the identity lacks that
permission; the rest of the run is unaffected. See
[Required Permissions](./permissions.md#optional-effective-nic-rules-and-routes-and-workspace-log-queries).

## Run logs

**Every run writes one log, `scout-run.log`, into its run folder — you do not have to ask for it.**
When something goes wrong, read the log before re-running anything.

`scout-run.log` holds the run metadata; DEBUG/VERBOSE extraction subphases; collector status,
rows, and elapsed time; processing and assessment timing; per-rule evidence counts; renderer
completion; warnings; everything Scout printed to the console (`[CONSOLE]` lines); the diagram
builder's messages (`[DIAGRAM]` lines); and, on failure, the full error record including script,
line, and stack trace. This detail is written by default without enabling console `-Debug` or
`-Verbose`. Inventory-only, assessment-only and combined runs all write it from the first second.

A multi-tenant run is one scan, so it writes **one** `scout-run.log` at the run root. Each tenant
gets a labelled section (`Tenant section`, then `Tenant 2/5 started: ...` and `Tenant 2/5
finished: ... -> Completed`), and the tenant folders hold that tenant's data, not a log. Before
3.18.2 there were also `scout-console.log` (a console transcript) and `DiagramLogFile.log`; both
are now folded into `scout-run.log`.

### Azure SDK request detail

For each Azure call, the Az modules can emit about fifty debug records: the token steps, the
HTTP request, and the full response body. Scout writes that detail to `scout-run.log` only
when it explains a problem: the call threw, or Azure answered with HTTP 400 or above. A
successful call adds one line with the dataset, status, attempts and elapsed time.

To capture the full SDK detail for every call, including successful ones, use either:

```powershell
Invoke-AzureScout -Debug                 # also prints it to the console
$env:AZURESCOUT_SDK_TRACE = '1'          # log file only; set before the run
```

Expect a much larger log and a slower scan with the trace on. Response bodies can contain
configuration values, so treat a traced log as sensitive.

The log lands next to the live outputs:

```
C:\Users\you\Documents\AzureScout\2026-07-25_152431_d6fc73cf\
├── scout-run.log
├── report-react.html
├── AzureScout_Report_2026-07-25_15_24.json
└── evidence.json
```

A failed run prints the log path before it exits:

```
  The run failed. Full detail written to: C:\...\2026-07-25_152431_d6fc73cf\scout-run.log
```

The failure block in `scout-run.log` looks like this — the script and line are the fastest
route to a diagnosis, and are exactly what a bare console error does not give you:

```
[2026-07-25 15:58:09.445] [ERROR] ---------------- RUN FAILED ----------------
[2026-07-25 15:58:09.476] [ERROR] Message    : The term 'Invoke-AzCostManagementQuery' is not recognized...
[2026-07-25 15:58:09.587] [ERROR] Script     : ...\Modules\Private\Extraction\Get-AZTICostInventory.ps1
[2026-07-25 15:58:09.620] [ERROR] Line       : 49
[2026-07-25 15:58:09.682] [ERROR] ScriptStackTrace :
[2026-07-25 15:58:09.711] [ERROR]     at Get-AZSCCostInventory, ...
```

Logging is best-effort by design: if the log cannot be written the run still proceeds, warning
once. A lost log is a lost diagnostic, never a lost report.

## Debugging

The file log already contains DEBUG/VERBOSE detail. To mirror additional step-by-step diagnostics
to the console while the run is active, enable debug output:

```powershell
Invoke-AzureScout -TenantID '00000000-...' -Debug
```

This produces timestamped log entries for each extraction step, module execution, and API call.

## A worksheet looks wrong after upgrading — force the previous collector engine

Most inventory collectors are defined declaratively (`manifests/collectors/<Category>/<Name>.psd1`)
and executed by a shared interpreter rather than by their own script. Each definition is proven to
produce the same rows as the script it replaced, and a full processing pass produces a
byte-identical report cache either way — but if a worksheet ever looks wrong and you need to rule
the interpreter out, set this before the run:

```powershell
$env:AZURESCOUT_FORCE_IMPERATIVE_COLLECTORS = '1'
Invoke-AzureScout -TenantID '00000000-...'
```

Every collector then runs as its original script, exactly as releases up to v2.9.0 did. Accepted
values are `1`, `true`, `yes` and `on` (case-insensitive); anything else — including `0` and
`false` — leaves the normal path in place. Clear it with
`Remove-Item Env:\AZURESCOUT_FORCE_IMPERATIVE_COLLECTORS`.

If that changes the output, the difference is a genuine defect worth reporting: attach the
worksheet and the collector name.

The run log records which engine ran each collector — look for `Collectors declarative` and
`Collectors imperative` in the processing phase summary.

## Pre-flight Permission Check

Run the permission checker standalone to validate access before a full inventory:

```powershell
$result = Test-AZSCPermissions -TenantID '00000000-...' -Scope All
$result | Format-List
```

The `Details` array contains per-check results with remediation guidance for any failures. The
output is a per-collector impact table, not a bare READY/PARTIAL/INSUFFICIENT verdict — a denied
permission names the exact collectors that will come back empty rather than a generic warning. A
denied Microsoft Graph permission also reaches PowerShell's warning stream, so a scripted caller
(a pipeline step, a scheduled Automation Account run) can detect it with `-WarningVariable` or by
capturing stream 3, not only a human watching coloured console output. See
[Permissions](./permissions.md#pre-flight-validation).

## Complete Removal (Uninstall)

If you need to completely remove Azure Scout and ensure no old, cached modules are loaded in future sessions, run the following commands. This forces PowerShell to unload the module from memory, uninstalls all registered versions, and physically deletes any lingering cached folders across your module paths.

`powershell
# 1. Unload from current active memory
Remove-Module AzureScout -ErrorAction SilentlyContinue

# 2. Uninstall all registered versions
Uninstall-Module AzureScout -AllVersions -Force -ErrorAction SilentlyContinue

# 3. Aggressively hunt down and delete any physical artifact folders left behind
$modulePaths = ($env:PSModulePath -split ';') | Where-Object { $_ -ne '' }
foreach ($path in $modulePaths) {
    $target = Join-Path $path "AzureScout"
    if (Test-Path $target) {
        Remove-Item -Path $target -Recurse -Force -ErrorAction SilentlyContinue
    }
}
`

> [!IMPORTANT]
> Once you run these commands, you **must close your PowerShell terminal completely** and open a new one to fully flush the session cache.
