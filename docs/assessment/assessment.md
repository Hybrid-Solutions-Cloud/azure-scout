---
description: Run a read-only CAF/WAF assessment with AzureScout — architecture, every run mode, the assessment registry, and minimum auth per scan type.
---

# CAF/WAF Assessment Platform

Introduced in **v2.0.0**, AzureScout can score a tenant against the Microsoft
**Cloud Adoption Framework (CAF)** design areas and **Well-Architected
Framework (WAF)** pillars — not just inventory it. The assessment is
**read-only** end to end (ARM Reader at the management-group root, plus
read-only Graph app permissions for a subset of scans — see
[Auth & permissions per scan type](./assessment-permissions.md)).

::: info Inventory and assessment are different questions
**Inventory** answers *"what is there?"* — a list of resources and their
properties, no opinion attached. **Assessment** answers *"is what is there any
good?"* — findings, a Pass/Fail/Partial verdict per rule, and a score, measured
against CAF/WAF. Assessment always *consumes* inventory (you cannot score what
has not been discovered); inventory stands alone and needs no assessment to be
useful. This page is about assessment. For the resources themselves, run
`Invoke-AzureScout` without `-Assessment` — see [Overview](../guide/overview.md).
:::

::: tip PowerShell 7 required
**PowerShell 7 on PowerShell Core** — for the whole module, not just this mode.
`AzureScout.psd1` declares `PowerShellVersion = '7.0'` and
`CompatiblePSEditions = @('Core')`, so `Import-Module` rejects Windows
PowerShell 5.1 outright. The manifest declares the core inventory and
assessment modules; assessment mode may additionally need a `.NET SDK` for the
PowerPoint tier — see [Assessment Prerequisites](./assessment-prerequisites.md).
The PowerPoint tier is currently on hold, so the `.NET SDK` is not needed for a run today.
:::

::: info One command
Assessment is a mode of `Invoke-AzureScout`, not a separate tool:
`Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone'`. The former standalone assessment
command was removed in v3.0.0; use the unified entry point — see [Overview](../guide/overview.md).
:::

## Architecture — three layers, JSON on disk

```
COLLECT  --collect.json-->  ASSESS  --findings.json-->  REPORT
```

Each layer runs independently from its JSON input, so you can collect once
and assess later, or re-render reports from an existing findings set without
re-scanning.

| Layer | What it does |
|-------|--------------|
| **Collect** | Read-only Azure Resource Graph queries produce a normalized `collect.json`, including a per-domain `domains.*` namespace. |
| **Ingest** | Folds governance data (natively collected by default — see below) and Azure Advisor into the same `collect.json`. |
| **Assess** | A declarative rule engine grades the collected data — **395 rules across 44 rule files** (170 evaluated automatically, 225 requiring manual confirmation) — producing scored `findings.json` with a prioritized gap list. |
| **Report** | Renders `findings.json` into tiered deliverables. |

::: info Governance data is collected natively — no AzGovViz dependency
`Import-Governance` (`src/ingest/Import-Governance.ps1`) is the **default**
governance collector for the 26 assessments that need governance data
(`CAF: Azure Landing Zone`, `Management`, `Identity`, `Scout: Governance Baseline`, `Policy` — their
manifest `Ingest` value is `Governance`, not `AzGovViz`). It populates
`collect.json`'s `governance` object natively from Azure Resource Graph
(policy assignments, role assignments, management groups) plus ambient-token
ARM REST calls (budgets, resource locks) — no cloned repo, no `AzAPICall`
install prompt, fully unattended. It needs only **ARM Reader at the
management-group root**, same as every other assessment — no additional
Graph permission.

Since AB#6779, four of those five datasets are collected once by the
collection pass (`src/collect/Get-ScoutGovernanceDataset.ps1`) rather than
here: role assignments, policy assignments, resource locks and budgets. That
is what lets the inventory report render them as worksheets — `Role
Assignments`, `Policy Assignments`, `Resource Locks` and `Budgets` — without
a second round trip. `Import-Governance` reuses whatever the collect pass
hands it and queries only what it is not given, so the call count for an
assessment run is unchanged. Management groups are still collected here.

The third-party Azure Governance Visualizer remains available as an **opt-in**
`Ingest` value if you want it specifically, but nothing depends on it by
default anymore. Live-verified against the HCS tenant: real policy/role
assignments are collected, CAF governance/identity rules score real
Pass/Fail, and the ALZ benchmark degrades to an explicit `Unknown` — not a
false 0% — when management-group data isn't visible to the identity running
the scan. One dataset is intentionally always empty: `classicAdministrators`
(a retired API — the CAF-IDN-03 rule asserts `notExists`, so empty is
compliant).

PIM is collected, through Azure RBAC rather than Graph. Earlier releases said
`pimEligibility` needed an Entra ID P2 license plus a Graph permission and left it
empty; that was wrong about the route. `Get-AzRoleEligibilitySchedule` and
`Get-AzRoleAssignmentSchedule` are Azure Resource Manager reads the **Reader**
role covers, and the collection pass was already making the first one per
subscription and discarding the answer. They now arrive in `collect.json` as
`governance.pimEligibility` (who *can* elevate) and `governance.roleAssignmentSchedules`
(who has access now, and whether it needed an activation: `accessType` is `Eligible`,
`Standing` or `Activated`; `privilegedRole` is true for Owner, Contributor, User Access
Administrator and Role Based Access Control Administrator). Rows hold ids, role name,
scope and dates only — never a display name or e-mail address.
`governance.pimEligibilityAvailable` is true **only when every subscription
answered** (an empty answer counts), `roleAssignmentSchedulesMeasured` is the same
for the assignment schedules and `privilegedAccessMeasured` needs both;
`pimEligibilityReason` says why not. The PIM rules gate on those flags, so a
subscription Scout could not read makes them **Not assessed**, never a Fail.

Entra Conditional Access arrives the same way as `domains.identity.conditionalAccess`:
every policy with its raw `conditions`, `grantControls` and `sessionControls` plus
computed booleans the rules test (`enabled`, `requiresMfa`, `targetsAllUsers`,
`targetsAllApps`, `targetsAzureManagement`, `targetsAvd`, `blocksLegacyAuth`,
`hasExclusions` and more), the named locations (counts, never address ranges) and the
Security Defaults state. It comes from the rows the inventory pass already read, or from one
direct Graph read when that pass did not run Entra, and not at all under `-Scope ArmOnly`.
`Collected` is false, with a `Reason`, when Graph refused (it needs `Policy.Read.All` and a
reader role, and Entra ID P1); the rules that read it gate on `Collected`. A policy
counts as requiring MFA only when it is **enabled** (report-only is not enforced) and no
other grant control can stand in for MFA (an operator of OR with a compliant-device
control makes it "MFA or a compliant device"). `domains.identity.directoryRoles` holds the
Entra directory role assignments from the inventory pass, and the eligible ones only
when the sign-in's token carried `RoleEligibilitySchedule.Read.Directory`
(`eligibilityCollected` says which).

Azure VMware Solution arrives in two parts. A private cloud (`Microsoft.AVS/privateClouds`) is indexed by
Resource Graph, so `compute.privateClouds` carries its own properties: availability strategy and zones, the
management cluster size, the ExpressRoute circuit, encryption status and the customer-managed key's state
(`encryptionKeyState`, Connected or AccessDenied), the second zone and circuit of a stretched cloud, the DNS
zone type, a count of extended network blocks, whether a virtual network id is set (a Generation 2 cloud),
provisioning state and the managed identity type. Its **children** are not indexed, so thirteen ARM reads
(api-version 2025-09-01, one GET per private cloud and two per cluster, none when the estate has no AVS)
fill `domains.avs`:

| `domains.avs.` | Read from `{privateCloud}/…` | Rows |
|---|---|---|
| `clusters` | `clusters` | one per cluster: SKU, size, host count, state, `minimumHosts` (3, or 6 for a stretched cloud), `belowMinimumHosts` |
| `datastores` | `clusters/{cluster}/datastores` | one per datastore: storage kind (NetApp, DiskPool, ElasticSan, PureStorage), status, state |
| `placementPolicies` | `clusters/{cluster}/placementPolicies` | one per policy: type, state, affinity, member counts |
| `maintenances` | `maintenances` | one per maintenance: component, state, whether Microsoft scheduled it, start time, readiness |
| `addons` | `addons` | one per private cloud: `srmEnabled`, `vrEnabled`, `hcxEnabled`, `arcEnabled`, HCX offer, counts |
| `globalReachConnections` | `globalReachConnections` | one per private cloud: connections, connected, with a peer circuit |
| `authorizations` | `authorizations` | one per private cloud: a count and a failed count |
| `cloudLinks` | `cloudLinks` | one per private cloud: links and active links |
| `segments`, `dhcpConfigurations`, `dnsServices`, `gateways` | `workloadNetworks/default/…` | one per private cloud: counts of segments (failed, with DHCP ranges), DHCP servers and relays, DNS services, gateways |
| `iscsiPaths` | `iscsiPaths` | one per private cloud: a count |

Each dataset has a `…Measured` flag that is true only when a GET of it was answered, and the rules gate on it:
a list Scout could not read is **Not assessed**, never a Fail. For the one-row-per-private-cloud datasets a
private cloud whose own list failed has no row, so it is never reported as lacking the thing. Rows are built
from an allow-list, so what a response carries beside the settings never reaches `collect.json`: the SRM
licence key, ExpressRoute authorization keys and ids, the Global Reach peer circuit and its key, a linked
private cloud's id, storage target ids, host names, VM ids, IP addresses and ranges, NSX paths and DNS zone
names. The private cloud's diagnostic setting (the VMware syslog) joins the diagnostic sweep, so
`opsPosture.diagnosticCoverage` has a `microsoft.avs/privateclouds` row. These datasets are not inventory
worksheets (no collector manifest declares them, as with the other ARM-child datasets): they feed the
assessment, and every swept child is also listed in the discovery index (`Discovery.json`) under its real
ARM type — `microsoft.avs/privateclouds/clusters`, `…/datastores`, `…/addons`, `…/workloadnetworks/segments`
and so on — in the Compute category, and appears in the React report under Compute, other discovered
resources. The other ARM-child datasets that keep a whole response or grow with use (a diagnostic setting, a blob
container, a Log Analytics table) are not listed in the index one by one: a synthetic row is enrichment of a base
resource with the same id, and a child has none. The mirroring rule is in the next section.
:::

### Sub-resources below the top level: Front Door, SQL, Azure Local, Event Hubs, Service Bus, App Service and API Management

Resource Graph indexes the top-level resource but not what hangs off it, and most of the Well-Architected
checks for these services are about the child: whether a Front Door origin group has a second origin, whether
a database has transparent data encryption, whether a SQL server's firewall allows every address. Twenty-six
more ARM reads, declared as a table in `Get-ScoutArmChildResource` (`$DepthSpec`, one entry each), fetch them 8
at a time with the datasets above. **A parent type the estate does not have costs no request.** Every row is
built from an allow-list, counts and booleans, and each dataset has a `…Measured` flag that is true only when a
GET of it was answered, so a list Scout could not read is **Not assessed**, never a Fail.

| Section | Dataset (`collect.json` key) | Read from `{parent}/…` | api-version | Rows |
|---|---|---|---|---|
| `domains.afd` (Front Door Standard / Premium profiles; a classic CDN profile is not asked) | `originGroups` | `originGroups` | 2025-04-15 | one per group: probe and load-balancing settings, session affinity, origin count, `hasRedundantOrigins`, `probeGap` |
| | `origins` | `originGroups/{group}/origins` | 2025-04-15 | one per origin: enabled, priority, weight, certificate-name check, Private Link |
| | `endpoints`, `routes` | `afdEndpoints`, `afdEndpoints/{endpoint}/routes` | 2025-04-15 | one per endpoint and route: HTTPS redirect, forwarding protocol, protocols, cache and compression, `httpNotRedirected` |
| | `customDomains`, `securityPolicies` | `customDomains`, `securityPolicies` | 2025-04-15 | one per domain (certificate type, minimum TLS, `tls12OrHigher`) and per policy (WAF set, associated domain count) |
| `domains.databases` (SQL) | `sqlBackupShortTerm`, `sqlBackupLongTerm`, `sqlTde` | `backupShortTermRetentionPolicies`, `backupLongTermRetentionPolicies`, `transparentDataEncryption` of each user database (not `master`; a dedicated pool is asked for TDE only) | 2025-01-01 | one per database: retention days and `meetsMinimumRetention` (7-day default), whether long-term retention is configured, TDE state |
| | `sqlFirewallRules` | `firewallRules` of each server | 2025-01-01 | one per server whose list answered: rule count, **allow-all** count, Azure-services count, /8-or-wider count — never an address |
| | `sqlEncryptionProtector`, `sqlSecurityAlertPolicies` | `encryptionProtector`, `securityAlertPolicies` of each server | 2025-01-01 | service- versus customer-managed key and rotation; threat-detection state, retention, counts of disabled alerts and e-mail recipients |
| `domains.hybrid` (Azure Local clusters) | `azureLocalUpdateSummaries`, `azureLocalSecuritySettings`, `azureLocalArcSettings` | `updateSummaries`, `securitySettings`, `arcSettings` | 2024-04-01 | update state, versions, last checked and updated; secured-core, WDAC and SMB-encryption assignments and `driftControlEnforced`; Arc aggregate state and node counts |
| `domains.integration` (Event Hubs and Service Bus) | `eventHubNetworkRuleSets`, `serviceBusNetworkRuleSets` | `networkRuleSets` (Event Hubs Standard and above, Service Bus Premium only) | 2024-01-01 | default action, public access, rule counts, `allowsAllNetworks` |
| | `eventHubAuthorization`, `serviceBusAuthorization` | `authorizationRules` | 2024-01-01 | one per namespace: rule, Manage and non-root Manage counts (keys are a POST and never asked) |
| | `eventHubEntities`, `serviceBusQueues`, `serviceBusTopics` | `eventhubs`, `queues`, `topics` | 2024-01-01 | partitions, retention and Capture; dead-lettering, duplicate detection, delivery limit; subscription count |
| | `apimGlobalPolicy`, `apimApis`, `apimNamedValues` | `policies`, `apis`, `namedValues` of each API Management service | 2024-05-01 | one per service: whether a global policy validates tokens, limits rate or filters IPs; API counts (HTTP allowed, no subscription, token authentication); named-value counts (secret, Key Vault-backed, inline) |
| `domains.web` (App Service) | `webAppAuth` | `config/authsettingsV2` (the "without secrets" GET) | 2025-05-01 | one per web app: built-in authentication on, required, action, providers on |

Front Door origins are read once per origin group and routes once per endpoint, in a second parallel wave,
so a profile costs 4 + origin groups + endpoints requests. A group whose origin list could not be read has
`originCount` and `hasRedundantOrigins` null — unknown, never "no origin".

What these responses carry beside the settings, and is therefore **never read**: Front Door host names,
probe paths, Private Link targets, route patterns and the DNS validation token; SQL firewall addresses, the
encryption protector's Key Vault key, and the alert policy's e-mail addresses and storage key; the Azure Local
Arc application and object ids and node names; the allowed addresses and subnets of a network rule set, an
event hub's Capture destination and a queue's forwarding targets; App Service client ids, secret setting names
and issuers; the API Management policy XML (scanned for `validate-jwt`, `rate-limit` and `ip-filter` and
dropped), an API's backend URL and every named value's value.

**Discovery.** "Everything deployable must be discoverable", so the sub-resources that are real ARM resources
are also listed in `Discovery.json` and the React report under their real types —
`microsoft.cdn/profiles/origingroups`, `microsoft.sql/servers/firewallrules`,
`microsoft.eventhub/namespaces/eventhubs`, `microsoft.apimanagement/service/apis` and so on — by one transform
(`ConvertTo-ScoutChildDiscoveryResource`, no Azure call). The rule: a dataset is mirrored when its rows are
built from an allow-list (so the twin carries exactly what the row carries) and each row is a deployable
sub-resource whose count is bounded by the parents and the configuration they hold. That covers the Azure
VMware Solution children, the datasets above, and the batch-2 settings (storage blob and file service
settings, SQL auditing and failover groups, web app configuration and basic-auth policies, Event Hubs geo-DR,
Redis Enterprise databases). Not mirrored, because they keep a whole response or are records and user data
that grow with use: diagnostic settings, storage lifecycle policies, Log Analytics tables and saved searches,
Sentinel connectors, blob containers, file shares, queues, tables, the machine learning datasets, reservation
utilisation, OpenAI deployments and backup instances.

Rules these datasets convert from manual to automated: `CAF-DB-03` (TDE on), `CAF-DB-05` (point-in-time
restore retention at least the 7-day default), `CAF-DB-06` (no allow-all firewall rule),
`WAF-SVC-AFD-04` (two enabled origins and a health probe), `WAF-SVC-AFD-05` (minimum TLS 1.2 on custom domains),
`WAF-SVC-SB-12` (a Premium namespace not open to every network), `WAF-SVC-APIM-10` (no inline secret named
value) and `WAF-AZLOCAL-SE-01` (drift control enforced). Six more manual rules now show what was read as
evidence and score nothing, because the judgement is the application's or the business's:
`WAF-SVC-AFD-06`, `WAF-SVC-APP-15`, `WAF-DATA-SQL-03`, `WAF-AZLOCAL-RE-02`, `WAF-ANALYTICS-CO-07`,
`WAF-ANALYTICS-PE-04`.

::: info `ArgQueryPack` is retired
The `ArgQueryPack` ingestor is gone. It re-ran six Resource Graph queries that
`Invoke-Collect` had already gathered, and it **overwrote** the collector's
results with worse copies — two of its six queries had no divide-by-zero
guard where the collector's had one, and a `-Force` replace from this
ingestor had already caused a live incident (a false `CAF-SEC-03`/`CAF-SEC-06`
fail from wiped networking data). If a manifest entry still names
`ArgQueryPack` in its `Ingest` list, it is now silently ignored (with a
verbose message) rather than run — no assessment depended on data that
`ArgQueryPack` alone provided.
:::

::: info Collect is now actually scoped by category
`Invoke-Collect.ps1`'s `-Categories` parameter (populated from each
assessment's declared `Collect` list, or your `-Category` override) **does
filter which Resource Graph queries run**. Every query in `Invoke-Collect` is
tagged with the `Collect` category name(s) whose rule files reference its
output — cross-domain references included (e.g. `waf.security` needs
`domains.databases.sqlServers`, so that query runs for both `Databases` and
`Security`). `subscriptions` always runs (base data every rule set needs).
Passing `-Categories '*'` (or an empty list, or omitting `-Category`/leaving
an assessment's own `Collect` list at `@('*')` — `CAF: Azure Landing Zone` and `Estate`
both do this) runs every query, same as before. The practical effect:
`-Assessment 'Assess: Security'` now collects a materially smaller set of resource
types than `-Assessment 'CAF: Azure Landing Zone'` (see the run below) — this is a
different mechanism from `Invoke-AzureScout`'s module-loading-level
[Category Filtering](../guide/category-filtering.md), but for the assessment platform
it now actually shrinks scan time and query volume, not just what gets
scored.

```powershell
# Pulls only Security-relevant resource types (Key Vaults, NSGs, private
# endpoints/DNS zones, SQL servers, ...) instead of the full ~25-query set.
Invoke-AzureScout -Assessment 'Assess: Security' -OutputFormat Json
```
:::

## Run modes

Every discovery category is an independently runnable, tagged assessment —
pass one, several, or `All` to `-Assessment`. All examples assume you've installed
and imported the module:

```powershell
# Install once, from the PowerShell Gallery
Install-Module -Name AzureScout -Scope CurrentUser -Force -AllowClobber

# Or import from a local clone
Import-Module ./AzureScout.psd1
```

### Full landing-zone assessment

Scores all 8 CAF areas and all 5 WAF pillars in one run, against an ALZ
benchmark diff.

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -OutputFormat All
```

### Single category

```powershell
Invoke-AzureScout -Assessment 'Assess: Security' -OutputFormat React
```

### Multiple assessments in one run

```powershell
Invoke-AzureScout -Assessment 'Assess: Networking','Assess: Security' -OutputFormat React
```

Findings from both are combined into one `findings.json` and one set of
reports for the run.

### Every assessment (`All`)

```powershell
Invoke-AzureScout -Assessment All -OutputFormat All
```

`-Assessment All` expands to every key in `manifests/assessments.psd1` —
currently **46 registry entries** (see the generated [Assessment Catalogue](../reference/assessment-catalogue.md)). Most are not distinct assessments — see
[the registry entries section below](#all-24-registry-entries-and-what-the-wizard-actually-offers)
and the [full registry](../design/assessment-registry.md) for what that number
actually breaks down into.

### Inventory + assessment in one collect (`-InventoryAndAssessment` / `-Both`)

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -InventoryAndAssessment -OutputFormat All
```

Runs the full inventory pass and the assessment from **one** Azure collection —
the assessment is handed the inventory's already-collected rows instead of
re-querying. Previously this collect-once path was reachable only by
answering "both" in the interactive wizard; `-InventoryAndAssessment`
(alias `-Both`) reaches it from a script or CI without going through the
wizard at all.

### Unattended, one-command run (`Invoke-ScoutPipeline`)

```powershell
Invoke-ScoutPipeline -Assessment 'CAF: Azure Landing Zone' -OutputFormat All -OutputPath 'D:\Reports\Scout'
```

`Invoke-ScoutPipeline` (exported public cmdlet, `src/Invoke-ScoutPipeline.ps1`)
runs collect → assess → report **headless** in one call, writing everything
into a single dated run folder. It is non-interactive throughout — it forces
`$ConfirmPreference = 'None'` and `$ProgressPreference = 'SilentlyContinue'`
for the duration of the run. By default it runs the read-only permission
pre-flight first (pass `-SkipPermissionAudit` to skip it), and it wraps the
orchestrator in try/catch so a failure in one exporter degrades the run to
`PartialSuccess` rather than losing the output that did succeed.

It writes two summary files into the run folder alongside the usual report
tiers:

- `pipeline-summary.json` — CI-facing: `schemaVersion`, `startedOn` /
  `finishedOn`, `elapsedSeconds`, `assessments`, `formats`,
  `findingsByStatus`, `permissionAudit`, and `outcome` (one of `Success`,
  `PartialSuccess`, `Failed`).
- `pipeline-summary.md` — the human-readable equivalent.

`Invoke-ScoutPipeline` returns the run-folder path. It only throws (and sets
`$LASTEXITCODE = 1`) when `outcome` is `Failed` — a `PartialSuccess` outcome
returns normally so a CI step can inspect `pipeline-summary.json` and decide
what to do with a partial run.

Parameters: `-Assessment`, `-OutputFormat` (default `All`), `-OutputPath`,
`-ManagementGroupId`, `-Category`, `-SkipPermissionAudit` — the same run-mode
semantics described throughout this page apply
here too.

### Collect once, assess later (`-CollectOnly` / `-FromCollect`)

```powershell
# Stop after Collect — writes collect.json and returns its path
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -CollectOnly

# Re-run Assess + Report from that saved collect.json, no re-scan
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -FromCollect 'C:\AzureScout\2026-07-20_101500\assessment-report\collect.json' -OutputFormat React,JsonEvidence
```

Useful for iterating on rule changes or re-rendering a different output tier
without re-querying Azure.

### Permission pre-flight (`-PermissionAudit`)

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone','Assess: Identity' -PermissionAudit
```

Checks read-only access for the requested assessment(s) **before** any
collection runs — see [Auth & permissions per scan type](./assessment-permissions.md)
for exactly what this does and does not verify.

### Scoping to a management group (`-ManagementGroupId`)

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -ManagementGroup 'contoso-root-mg' -OutputFormat React
```

::: warning Scopes Collect too now — and the benchmark still needs MG-root visibility
`-ManagementGroupId` is passed to `Invoke-Collect`,
which pass it through as `Search-AzGraph -ManagementGroup` on every Resource
Graph query (and, if you've opted into the legacy `AzGovViz` ingestor, to
`Import-AzGovViz` too). Omit it and Collect keeps tenant-wide behavior (no
`-ManagementGroup` filter is passed to `Search-AzGraph` at all — not an
empty/wildcard scope, the parameter is left off entirely).

For the **26 assessments that ingest governance data** — every one marked **Gov** in the
[Assessment Catalogue](../reference/assessment-catalogue.md), including `CAF: Azure Landing Zone`,
every `CAF:` design area and every `WAF:` pillar — the **native**
`Import-Governance` collector (the default `Ingest = Governance`) runs
regardless of whether `-ManagementGroupId` is supplied — it does not silently
skip. What actually needs management-group visibility is the **ALZ benchmark
diff**: if the identity running the scan doesn't have Reader at the
management-group root (with or without `-ManagementGroupId` set), the
benchmark degrades to an explicit `Unknown` — not a false 0% — rather than
failing loudly. See [Auth & permissions per scan
type](./assessment-permissions.md#-managementgroupid-and-governance-data-collection).
:::

### `-Scope`

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -Scope All        # default
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -Scope ArmOnly    # identical to All today
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -Scope EntraOnly  # throws -- see below
```

::: info EntraOnly throws instead of silently collecting nothing
The assessment platform's Collect layer is ARG/ARM only — there is no
Graph-based collection path in `Invoke-Collect`. `-Scope EntraOnly` used to be
accepted and silently produce a run that could never gather any data;
it now **throws immediately** with a redirect to the tool that actually has
an Entra collection path:

```
Invoke-AzureScout collects ARM/Resource Graph data only -- the assessment
platform's Collect layer has no Entra ID collection path. Use
'Invoke-AzureScout -Scope EntraOnly' for Entra ID inventory instead.
```

`ArmOnly` and `All` remain accepted and behave identically (both just run the
ARM collect) — kept for forward compatibility rather than removed, since
`Invoke-Collect` has no ARM-vs-Entra branch to differentiate them. This
differs from `Invoke-AzureScout -Scope`, which does gate ARM vs. Entra
extraction in inventory mode (see [Usage Guide](../guide/usage.md#scope)) — use
that cmdlet for Entra ID inventory.
:::

### `-Category` override

```powershell
Invoke-AzureScout -Assessment 'Assess: Compute' -Category Compute,Storage
```

`-Category` replaces the categories recorded for the run — and, per the note
above, this now **does** change what `Invoke-Collect` actually queries (it
runs only the queries tagged for the categories you pass, plus base data).
It never changes which **rules** are scored (`Compute`'s `Rules` stay
`waf.reliability`/`waf.cost`/`waf.performance` no matter what `-Category` you
pass) — so overriding `-Category` to something narrower than what those rules
need can starve them of data (they'll show `Unknown`/fail-vacuously instead
of a real result). Prefer leaving `-Category` unset and letting each
assessment use its own manifest-declared `Collect` list, which is kept in
sync with what its `Rules` actually reference.

### `-OutputFormat` — supported deliverables

::: danger The React report is the one supported deliverable
Only `React`, `Json` and `JsonEvidence` are emitted today in inventory-only, assessment-only, and
combined runs. `PowerBi`, `Html`, `Pptx`, `Excel`, `Markdown`, `AsciiDoc`, `Word`, `Pdf`,
`EChartsDashboard` and `GovernanceReport` are **on hold** (**AB#6922**) — the
renderers still exist and are still tested, but they are being rebuilt to generate *from* the
React report rather than alongside it, so a document and the page it came from can never disagree.

Held names still bind for script compatibility, but they warn and are skipped. Export to
Markdown, JSON, CSV, PDF (print) or a
standalone HTML copy **from the React report page itself**. See
[Report tiers](./configuration.md#report-tiers).
:::

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -OutputFormat Json
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -OutputFormat JsonEvidence
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -OutputFormat React
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -OutputFormat React,Json,JsonEvidence
```

`-OutputFormat` also accepts an array (`-OutputFormat React,Json`). `React`
produces a single self-contained `report-react.html` — a multi-page application in one file
(Overview, Inventory & audit, Assessments and a full conformance register per assessment,
Diagrams, Data & drift, Remediation plan) with an Executive / Consultant / Data view-depth
toggle, a light/dark theme toggle, and Markdown / JSON / CSV / Print / standalone-HTML exports.
Its structure is normative — see
[the React report section contract](../reference/react-report-section-contract.md).
`Word`, `EChartsDashboard` and `Pdf` were self-contained tiers added in v2.2.0 and are now held —
see [Report tiers](./configuration.md#report-tiers). The same `-OutputFormat` parameter is
available on `Invoke-ScoutPipeline`.

### `-OutputPath`

```powershell
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -OutputPath 'D:\Reports\Scout'
```

Each run writes into a timestamped subfolder (`<OutputPath>/yyyyMMdd_HHmmss/`).

## All 46 registry entries — and what the wizard actually offers

The full catalogue — description, `Collect`/`Ingest`, CAF areas / WAF
pillars, and legacy manifest report-tier metadata, generated from
`manifests/assessments.psd1` — lives in the
**[Assessment Registry](../design/assessment-registry.md)**. Minimum auth per
assessment lives in **[Auth & permissions per scan type](./assessment-permissions.md)**.

::: warning What the 46 registry entries actually are
`manifests/assessments.psd1` has **46 keys**. They are not 46 unrelated products, and they
are no longer mostly views over one roll-up — the AB#6746 restructure turned the per-pillar
and per-design-area assessments into real scored entries. They group as:

- **11 Cloud Adoption Framework** — one per design area (`CAF: Governance`, `CAF: Security`,
  `CAF: Network topology and connectivity`, …) plus the `CAF: Azure Landing Zone` roll-up, which pulls in
  every CAF and WAF rule file at once.
- **9 Well-Architected Framework** — one per pillar (`WAF: Reliability`, `WAF: Security`, …),
  plus `WAF: Azure Local` and `WAF: Maturity Model`.
- **19 `Assess: ` service-category slices** — a category filter over the shared rule set, one
  per Scout inventory category. `Compute` filters what gets *collected*; `Assess: Compute`
  filters what gets *scored*, which is why they carry the prefix. The old unprefixed name
  still resolves, with a warning telling you what to change.
- **7 specialised and workload** — `Workload: AVS`, `Workload: AVS Landing Zone`, `Microsoft: CASA`,
  `Microsoft: DevOps Capability`, `Microsoft: FinOps Review`, `CAF: Migrate readiness` (formerly `Microsoft: SMART Migration`) and
  `Assess: Compliance`.

A few legacy sub-bundles still sit inside those groups — `Scout: Governance Baseline`,
`Scout: Monitoring Baseline` and `Scout: Update Manager`, each a narrower cut of a broader entry.
Two earlier entries are gone: `Policy` (byte-identical to `Scout: Governance Baseline`) and
`Estate` (declared no rules, so it scored nothing) were both removed under AB#6795 rather than
left to return a misleading "no findings".

### Renamed in v3.8.0 — old names keep working

Twelve registry keys gained a namespace prefix (`CAF:` / `Microsoft:` / `Scout:` / `Workload:`)
so the menu groups by who owns the checklist. Every old name still resolves — a run using one
proceeds against the new entry and prints a warning naming the replacement.

| Old name | New name |
|---|---|
| `LandingZone` | `CAF: Azure Landing Zone` |
| `CASA` | `Microsoft: CASA` |
| `DevOps Capability Assessment` | `Microsoft: DevOps Capability` |
| `SMART`, `Microsoft: SMART Migration` | `CAF: Migrate readiness` (Microsoft deletes SMART in January 2027; the assessment is now CAF Plan + Migrate) |
| `FinOps Review` | `Microsoft: FinOps Review` |
| `Cost` | `Scout: Cost Optimization` |
| `CrossResource` | `Scout: Cross-Resource` |
| `Monitoring` | `Scout: Monitoring Baseline` |
| `UpdateManager` | `Scout: Update Manager` |
| `Governance` | `Scout: Governance Baseline` |
| `AVS Workload` | `Workload: AVS` |
| `AVS Landing Zone` | `Workload: AVS Landing Zone` |

**The full list, with the rule files and the automated-versus-manual split behind each, is on
one generated page: [Assessment Catalogue](../reference/assessment-catalogue.md).** Prefer it
to any count written in prose here — it is generated from the registry and cannot drift.

**The interactive wizard hides any entry whose rule-file glob matches no file on disk.** An
entry that runs and silently returns zero findings reads as "nothing wrong" rather than
"nothing was checked", so it is left off the menu rather than shown. You can still run one
directly with `-Assessment <Name>` — the filter is a menu courtesy, not an authorization
check. `CAF: Migrate readiness` is gated separately, on whether the estate actually has migration data to score.
:::

## Partly read data: a check is never scored on it

**The rule.** A check never Passes or Fails on data that was only partly read. It reads **Not assessed**, and the
finding says why: which dataset, and how many of its reads did not answer. Counts and dataset names only -- never a
subscription, resource or user name.

That is easy to state and easy to break, because an empty list means two different things: "this estate has none" and
"the read failed". Scout used to report a dataset as available because *some* rows came back; a rule such as "no SQL
database has transparent data encryption turned off" then passed over 37 databases when 3 had never been read. Every
dataset now says whether **all** of its reads answered. An *empty answer counts as an answer* (a subscription with no
budget answered); a failed, denied, throttled or not-registered read does not.

| Where the data comes from | Flag in `collect.json` | True only when | Reason (when not) |
|---|---|---|---|
| Governance: policy assignments, role assignments, budgets, resource locks, management groups | `governance.policyAssignmentsAvailable`, `roleAssignmentsAvailable`, `budgetsAvailable`, `resourceLocksAvailable`, `managementGroupsAvailable` | every read answered (one query, or one read per subscription); for management groups, the tenant-level read answered (the narrower default-scope retry cannot see management groups, so it is not an answer) | `…Reason`: for example *Budgets was read for 39 of 42 subscription(s); 3 did not answer (HTTP 403)* |
| PIM schedules | `governance.pimEligibilityAvailable`, `roleAssignmentSchedulesMeasured`, `privilegedAccessMeasured` | every subscription answered | `…Reason` |
| Per-resource ARM reads (the sub-resource sweep: storage, SQL, web apps, Front Door, Azure VMware Solution and the rest) | `<dataset>Measured` and `<dataset>Complete`, for example `domains.databases.sqlTdeMeasured` / `sqlTdeComplete` | `Measured`: at least one read answered. `Complete`: **every** parent's read answered | `<dataset>Reason` |
| Diagnostic-settings coverage | `opsPosture.diagnosticCoverageMeasured` / `diagnosticCoverageComplete`, and `complete`, `asked`, `unread` on each type's row | every resource's read answered (per type on its own row) | `diagnosticCoverageReason` |
| Per-subscription REST reads | `management.advisorScoresComplete`, `security.defenderPlansComplete`, `hybrid.arcSitesComplete`, `governance.policyDefinitionsComplete`, `policySetDefinitionsComplete` | every subscription answered | the matching `…Reason` |
| Typed Resource Graph queries | `_meta.failedQueries[]` (`Key`, `Paths`, `Asked`, `Failed`, `Reason`) | the query answered for every scope | `Reason` |
| Azure Advisor | `advisorAvailable` | Resource Graph answered in full | none: the per-subscription fallback is never complete |

Every dataset read in part also gets a row in collection health (`_meta.collectionHealth`, shown in the React report
under *Collection health*) with `Status = Partial` and `ScopesAsked`, `ScopesAnswered` and `ScopesFailed`. A Partial row
never stops the rest of the collect from scoring.

### How a rule uses it

Which outcome partial data can make wrong depends on what the rule asks.

| The rule asks | Partial data can make this wrong | So with a flag that is not true |
|---|---|---|
| "no row matches the violation" (`countEquals: 0`, `notExists`, `countLessThan`) | a **Pass** (the violating row may be in the part nobody read) | Pass becomes **Not assessed**; a **Fail** is kept: a violation that *was* found is a fact |
| "a row matching the good state exists" (`exists`, `countGreaterThan`) | a **Fail** (the good row may be in the part nobody read) | Fail becomes **Not assessed**; a **Pass** is kept: a good row that *was* found is a fact |
| an exact count (`countEquals` above 0) | either | both become **Not assessed** |
| a percentage (`percentageAtLeast`) | every outcome (both the numerator and the denominator are partial) | **Not assessed** |

A rule declares this as data, in its `assert`:

```yaml
assert:
  type: countEquals
  value: 0
  gate: "$.domains.databases.sqlTdeMeasured"          # nothing was read at all: Not assessed, whatever the outcome
  completeGate: "$.domains.databases.sqlTdeComplete"   # read in part: only the outcome above is held back
```

`gate` is the all-or-nothing check (governance, PIM, Conditional Access and Advisor use it alone: their flags already
mean "every read answered"). `completeGate` takes a path or a list of paths that must all be open, and is only
consulted when the rule's outcome is one partial data could overturn. A path that matches nothing, or resolves to
`false`, is closed. Diagnostic-coverage rules about one resource type gate on that type's own row
(`…diagnosticCoverage[?(@.type == '…' && @.complete == true)]`), so an unread Key Vault does not hold back the storage rule.

A typed Resource Graph query that failed (it returns an empty list, which is also what "none" looks like) is recorded in
`_meta.failedQueries` with the dataset paths it feeds. Any rule whose `query`, `join` sides or `denominatorQuery` starts at
one of those paths reads **Not assessed**; no rule needs to declare anything.

### What the finding and the report say

A finding that reads Not assessed carries `NotAssessedReason` (the sentence above) and `NotAssessedCause`:
`Partial` (the data was read in part or not at all, and the collector says how much), `NotCollected` (a flag is closed
and nothing says why) or `NoData` (nothing of this kind exists in the estate -- not a collection problem). The React
report shows the reason under each Not-assessed check in the review agenda, adds a **Scopes** column (answered of asked)
to *Collection health*, and summarises how many checks each partial dataset held back.

### Drift across runs

Drift compares a run with the previous run of the **same tenant**. Every run under one report folder shares one history
(`<report folder>/.scout-history/findings-history.json`), assessment-only and combined runs alike; each record carries the
run folder and the tenant, so two tenants scanned into one folder are never compared with each other. A multi-tenant run
gives every tenant its own folder, so tenants stay apart by construction.

## Scoring

- Each rule evaluates to **Pass**, **Fail**, **Partial**, **Manual**, **Not assessed**, **Unknown**, or **Error**. A rule never Passes or Fails on data that was only partly read -- see [Partly read data](#partly-read-data-a-check-is-never-scored-on-it) below.
- Framework scores are the rule-count-weighted roll-up of area/pillar scores.
- `Unknown`/`Error` are surfaced, never silently dropped — a broken rule cannot inflate a score.
- The **`Manual`** status intentionally hands the un-automatable checks to a human, with the collected evidence already attached.
- A manual question **is scored once someone answers it**. Every run writes `assessment-questions.csv`; fill in the `Answer` column (Yes / Partial / No / N/A), or answer in the React report and download the answers, then run again with `-AssessmentAnswers`. Answered items are marked **Answered** (`Source = Answer`) so a reader can always tell a person's answer from Azure evidence. See [Questionnaire Answers](questionnaire-answers.md).


## Permissions

Every assessment needs **ARM `Reader` at the tenant-root management group**. There are no
exceptions, and a narrower scope degrades results to an explicit `Unknown` rather than a
false zero.

The full story — the per-assessment matrix, when Microsoft Graph permissions are actually
required, and precisely what `-PermissionAudit` does and does not verify — lives on one
page: **[Auth & permissions per scan type](./assessment-permissions.md)**.

```powershell
# Pre-flight before any collection runs
Invoke-AzureScout -Assessment 'CAF: Azure Landing Zone' -PermissionAudit
```

::: tip Why this section is short
This page used to restate the permissions model in full, giving three separate
descriptions of it across the documentation — this page, the assessment permissions page,
and the inventory [Permissions](../guide/permissions.md) page. They drifted, as three
copies of anything do. The detail now lives in one place and the other two link to it.
:::

## More on assessment

| Page | Contents |
|---|---|
| [Analysis features](./analysis-features.md) | Cross-run drift, cost anomaly detection, IaC gap detection, IoT deep coverage |
| [Configuration and report tiers](./configuration.md) | Saving/loading config, the three live outputs, and held legacy renderers |
| [Assessment Catalogue](../reference/assessment-catalogue.md) | All 46 assessments, their rule files, and the automated-versus-manual split |

## Design reference

The full architecture, rule catalogue, and decision records live in the
[Master Design & Plan](https://github.com/Hybrid-Solutions-Cloud/azure-scout/blob/main/pmo/plans/master-plan.md) and the
[assessment registry](../design/assessment-registry.md).
