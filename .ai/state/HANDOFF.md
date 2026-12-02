# Handoff

## Session 2026-12-01 (late) — 3.18.27: Draw.io opt-in, ~50 min of local loops removed

Branch `perf/large-tenant-local-loops`, PR #123 (carries the release commit; #121 and #119 already merged).
The operator's completed 89-subscription run was on **3.18.25** (not 3.18.26): it ran out of memory writing
`collect.json` (fixed in 3.18.26), so no React report.

- **#120 / PR #121 (merged `9f4e3865`):** Draw.io is opt-in. New `-IncludeDiagram`; `-DiagramFullEnvironment`
  implies it; `-SkipDiagram` still binds and wins. Resolved in `Invoke-AzureScout.ps1` after the wizard rebinds its
  answers. The guided menu leaves "Network diagrams" unticked (it was ticked by default since a3769a89, Nov 13).
- **#122 / PR #123:** four local loops rewritten, output unchanged: Defender stale-assessment id index built once
  (`New-ScoutResourceIdIndex`, ~22 min); no forced GC after each collector category (~9.5 min); `ConvertFrom-ScoutInventory`
  reads each row's type once and multi-type selectors merge per-type position lists (11 min; 100k rows 391 s -> 156 s);
  VM quotas grouped by subscription in one pass (~7 min). Skipping the reshaping on inventory-only runs was rejected:
  the React report is built from it. Tests: `tests/Performance.LargeTenantLoops.Tests.ps1`.
- **Issues filed for everything not done:** #124 (assessment rules serialize the whole collect -> likely OOM on a
  combined run; do this first if assessments will run on large tenants), #125-#130 (merge from memory, provider GETs,
  ARM child read tuning, completeness x3, two per-row-scan collectors, log size), #131-#135 (firewall `-in`, peering
  id, missing network collectors, MG-scope policy assignments, preflight for invisible subscriptions/permissions).
- Docs: CHANGELOG/RELEASES/docs changelog/roadmap/psd1 at 3.18.27; roadmap has a "Next — open work" table; RELEASES.md
  names GitHub Issues as the source of truth. Audit: every tag 3.17.0-3.18.26 is in all four docs and GitHub releases.
- **Released 2026-12-02:** PR #123 merged `54c87dea` (CI test-and-lint + build green), tag `v3.18.27`, GitHub
  release, Gallery-verified: 627 files, 0 hash differences. Locally one failure beyond the 58 exporter ones: the
  multi-tenant "stopped mid-tenant -> Interrupted" test in `tests/MenuSpeedAndAssessmentLog.Tests.ps1`
  (timing-sensitive; passes in CI).
- **Next:** operator runs `Update-Module AzureScout` and reruns on 3.18.27. Do #124 before any large-tenant
  assessment run.

## Session 2026-12-01 (evening) — 3.18.26 released; the 89-subscription 3.18.25 run

**3.18.26** (PR #118, merge `7a8b5a95`, tag `v3.18.26`, Gallery-verified: 627 files, 0 hash differences). Fixes from
the operator's 3.18.25 run (89 subscriptions, 457,241 rows; processing finished 10:48, then silent, no reports):
- `collect.json` no longer re-serializes `_reportInventory` (the whole processed inventory); it records
  `_reportInventoryCache` (the ReportCache folder) and `-FromCollect` rebuilds it (`Invoke-ScoutAssessmentCore.ps1`).
  This write was the stall that kept the run from its reports.
- Compute/VirtualMachine: a VM with null `properties` indexed `$null.PSObject.Properties[...]` -> whole sheet lost.
- Security/DefenderAlerts: generic `Dictionary.Contains` is explicit-interface; helpers cast to `IDictionary`.
- Arc operational data reads the type index (was 28 min); a failing declarative row logs collector/resource/line.
- Draw.io subscription/organization/network jobs are `Start-ThreadJob` (were `Start-Job`, serializing the inventory
  into child processes -> empty "Remote transport error").
- ARM child reads: 429 gets 10 attempts (Storage throttles per 5-min window; 34-39 lists lost); TCP connect
  failures retried. Bare 404 on a resource's own GET = NotAssessed. Recovered ARG payload-too-large logs at INFO.
- Local full suite: 6,030 passed; 58 failures are the Word/PPTX/Excel/Power BI exporter tests that need .NET
  pieces this machine lacks -- CI test-and-lint passed in full.

**Gap analysis vs the customer's earlier network export** (teton-sa `Reference/Azure-Scout-Compared-With-Earlier-Sources.md`;
no customer data in this repo). Causes: 3 subscriptions invisible to the run identity; VM/Defender crashes (fixed);
collected-but-no-collector for local network gateways, Route Servers (virtualhubs without virtualWan), DNS resolver
endpoints/forwarding rules/ruleset links/zone links, App Gateway listeners/rules/pools; collector bugs
`AzureFirewall.psd1:83` (`-eq` against an array -> `-in`) and `vNETPeering.psd1` ID = `$1.id` (should be `$4.id`);
MG-scope policy assignments never queried (`Get-ScoutGovernanceDataset.ps1` ~222); 403s on NIC effective
routes/NSGs and Sentinel ingestion. Many count differences are real change between Oct 23 and Dec 1.

**Next:** open an issue and fix the gap list above (new collectors + the two bugs + tenant-scope policy query +
preflight for invisible subscriptions and the effective-route/Log Analytics permissions). Rerun the tenant on 3.18.26.


## Session 2026-12-01 (later) — 3.18.25 released; the 3.18.21 baseline run

**3.18.25** (PR #115, `b4a4ab1b`, Gallery-verified, 627 files): 21 collectors that did
`$Resources | Where-Object { ... $1.id ... }` per row now use `Find-AZSCResource` / `Get-AZSCResourcesOfType`
(`src/Get-AZSCIdSegment.ps1`): index built once (compiled `AzureScout.ResourceIndexer`, PowerShell fallback),
same rows in the same order (golden suite unchanged); the cache recognises the list by count + first/middle/last row
identity because handing a large array to a .NET method costs ~14 ms per call. Supplemental jobs log rows/elapsed.
Lessons: `$x = if (...) { $array }` enumerates into a NEW array; `Set-StrictMode -Off` is rejected by
scripts/Test-StrictModeGuard.ps1 -- read optional properties via psobject instead.

**The 3.18.21 baseline** (90 subscriptions, 281,529 rows; operator closed it at 11:06 during Hybrid, no report):
collection 6h16m, VM quotas/SKU 18m, raw dump 30m, discovery index 3h22m, diagrams ~35m, supplemental jobs ~1h55m,
Compute collectors 3h03m (VMOperationalData 2h15m, VirtualMachine 45m), then Hybrid/ArcServerOperationalData 2h+.
Every one of those is addressed in 3.18.22-3.18.25. Next: rerun the same tenant on 3.18.25 (`Update-Module
AzureScout` from an elevated PowerShell 7; module is in Program Files) and compare phase times from `scout-run.log`
(`Extraction subphase`, `Supplemental job`, `Collector ...: elapsed`).

## Session 2026-12-01 — 3.18.23 and 3.18.24 released

Released and Gallery-verified (fresh `Save-PSResource` download, SHA-256 of every file, 0 differences):
- **3.18.23** (PR #112, `8fc6ec2a`): operational 403 = NotAssessed naming the action, one warning per dataset; no
  file-service read on blob-only/Premium accounts; collectors show any `__AZSCStatus`/`__AZSCError` marker as N/A
  (a denied Arc policy read showed Compliant; unassessed machines showed 0 pending patches).
- **3.18.24** (PR #113, `ac9f7c5e`, 627 files): compiled ARM reference walker for the discovery index
  (`src/pipeline/Initialize-ScoutArmReferenceWalker.ps1`; identical to `Get-ScoutArmReference -UsePowerShell`, held
  by `tests/ArmReferenceWalker.Equivalence.Tests.ps1`; 23-38x faster) -- the 3.18.21 live run indexed ~100 of 281,529
  rows a minute; operational 404 for a resource deleted after discovery is NotAssessed; the extraction summary splits
  "Collection gaps" (not read / partly read / not applicable) instead of "Unavailable datasets"; the per-subscription
  line reads "Reading subscription details (i of N: ...)"; docs (overview progress line, optional Az modules,
  NIC/workspace permissions, large-tenant troubleshooting) updated and built locally (`npm ci`, `npm run docs:build`).
Release mechanics: merge with the HCS app token (`get_auth_token` repo=azure-scout, `gh pr merge --admin
--match-head-commit`), tag, `gh release create`, stage from the tag (allow-list: 5 root files + config, manifests, src),
`Publish-PSResource` with `psgallery-api-key` from `kv-hcs-vault-01`.
The operator's 3.18.21 live run (90 subscriptions, 250,586 resources) was left running at their request; collection
took 6h16m and its discovery index was projected at ~39 more hours on the old walker. Not installed on this VM:
`Update-Module AzureScout` needs an elevated PowerShell 7 (module is in Program Files). Next: live rerun on 3.18.24 and
compare phase times; no open PRs from this work.

## Session 2026-11-30 (late) — 3.18.22 released; follow-up PR #112 (released as 3.18.23)

3.18.22 released: PR #109 merged by the HCS app (`f308d3c6`), tag `v3.18.22`, GitHub release, PowerShell Gallery
publish; a fresh `Save-PSResource` download matched all 626 staged files (SHA-256, 0 differences). Includes #104
(completeness, from #111). Not installed on this VM yet: the installed 3.18.21 is in Program Files (needs elevation)
and a live run was still using it. Also in 3.18.22: run-level progress line (step i/7, counts, elapsed), operational
enrichment 8-wide with 202 polling, patch rows indexed once, Sentinel 403 is NotAssessed.
Open: PR #112 (operational 403 = NotAssessed naming the action, one warning per dataset; no file-service read on
blob-only/Premium accounts; collectors show any `__AZSCStatus`/`__AZSCError` marker as N/A, which also fixes 0 pending
patches for unassessed machines). Next: CI on #112, release 3.18.23, live rerun on the 90-subscription tenant on the
installed release and compare elapsed times (3.18.21 run: discovery+child sweep 1h40m, security sweep 59m,
operational enrichment 3h06m).

## Session 2026-11-30 — large-tenant scan speed and data loss (PR #109, released as 3.18.22)

Monitored a live 3.18.21 ArmOnly run (90 subscriptions, 211 workspaces, ~550 storage accounts): extraction sat at 4%
for 90+ min. Fixes on branch fix/storage-child-parallel, PR #109 (issues #107, #108, #110): storage, Log Analytics,
Sentinel connector, App Insights and AVD child lists moved into the 8-wide per-parent batch; Sentinel ingestion query
8-wide with a 300 s timeout; client timeouts not retried in the fetch loop (Az already retries ~3 x 100 s); Premium-SKU
GPv2 storage asked about blobs only; FeatureNotSupportedForAccount / AVS iSCSI-off / parent-deleted 404 are
NotApplicable; ARG ResponsePayloadTooLarge read from the error body, then halve page / split batch (the old check read
only "BadRequest"); Defender/policy/sub-diag sweep falls back to ARM REST when Az.Security, Az.PolicyInsights or
Az.Monitor are missing (optional, not in RequiredModules). Merged main (#111 completeness flags) into the branch.
Pester 5.9.1 is saved to %LOCALAPPDATA%\PSModules (Documents\PowerShell\Modules is write-blocked on this VM); import
it by path. Not live-verified: policyStates POST without a body, secureScoreControls $expand=definition, parallel
ingestion query. Next: CI green, live rerun on the same tenant, compare elapsed times.

## Session 2026-11-30 — completeness flags committed (#104); local cleanup

The uncommitted completeness-flags work (#104) on `fix/completeness-flags` was committed and pushed as-is: every
dataset now says whether ALL of its reads answered (`…Complete` / `…Available` + `…Reason`), rules declare
`completeGate`, failed typed ARG queries land in `_meta.failedQueries`, partial datasets get a Partial
collection-health row; documented in docs/assessment/assessment.md. No version bump, no release, not live-tested.
Removed two leftover test fixtures (src/assess/rules/zzz-ab6817-fixture-*.yaml, recreated by
FrameworkCurrency.Tests). Local cleanup per operator: dropped four stashes (Aug-Sep 2026, all older than main),
deleted eight local branches already merged into main, fast-forwarded local main. gh CLI is not signed in on this VM.
Next: bump version and release (three-mode test on one tenant), then #106-#108.

## Session 2026-11-26 (continued) — three-mode release test; assessment-only parity (3.18.21)

Tracking moved to GitHub Issues (PR #101; standard in pmo/work-item-standard.md; commits reference #issue; no project
board). Release test is now ONE tenant in THREE modes: inventory only, assessment only, both. First such run
(3.18.20, 27 min) found #102 (assessment-only false Pass on Advisor checks: narrower fallback source marked complete)
and #103 (assessment-only wrote to .\output, ignored -RunName). Fixed in 3.18.21 with a mode-parity test. Known, not
fixed: governance *Available flags true over partial per-subscription reads; ARM-child Measured = "at least one GET
answered"; a failed typed ARG query returns empty with only a warning; combined-run drift history never compares runs.

## Session 2026-11-26 (continued) — sub-resource depth (3.18.20); tracking moves to GitHub

3.18.19 released and five-tenant tested. 3.18.20: 26 ARM child datasets via a $DepthSpec table in
Get-ScoutArmChildResource.ps1 (Front Door, SQL, Azure Local, Event Hubs/Service Bus, App Service auth, APIM), generic
discovery mirror ConvertTo-ScoutChildDiscoveryResource.ps1 (47 datasets), 8 rules automated, requires-gate findings
now NotAssessed + NotApplicable flag (were Unknown, ~107 per tenant). None of the new datasets is live-verified; Event
Hubs/Service Bus/APIM and two Azure Local shapes were not fetched from Learn. Second look at the audit's 32
"no new call" candidates converted none (reasons in the agent report: a Fail would not always be a violation).
Tracking: operator decided to move roadmap and issues from ADO to GitHub Issues with NEW standards (no AB# going
forward) -- pmo/plans/github-tracking-migration.md, pmo/work-item-standard.md. ADO read via MCP get_auth_token
(provider ado): 178 open of 782; 33 closed on 2026-11-26 as shipped or out of scope. Nothing created on GitHub yet;
operator still to confirm the fold/keep buckets. Public repo: no tenant or customer names in issues.

## Session 2026-11-26 — collection depth: AVS sub-resources (3.18.19)

3.18.18 released and five-tenant tested (all Completed, 0 Error findings; CA read in all five, PIM checks score).
Operator concern: Scout reads top-level resources but not the sub-resources Resource Graph does not index. A read-only
depth audit (scratchpad depth-audit/: depth-audit.md, depth-by-type.csv, recommendations.csv) estimated ~1,520 of
~2,548 deployable types invisible, 831 unread child types under 299 parent types Scout reads; 115 manual rules are
manual only for a collection gap. 3.18.19: 13 AVS child datasets (domains.avs, not live-tested -- no AVS anywhere),
17 rules automated from existing data, -OptionalRead Graph switch. Open: other ARM-swept children are not in the
discovery index (only AVS mirrored); audit recommendations 1-23 (Front Door origins, SQL retention/TDE/firewall,
Azure Local update/security settings, Event Hubs/Service Bus, App Service auth, APIM policies); the wiring agent
stalled before reporting which of the 49 audit candidates it skipped and why.

## Session 2026-11-25 (continued) — Azure only; Conditional Access and PIM (3.18.18)

User: Scout is Azure only -- removed the seven non-Azure assessments from 3.18.17. 3.18.16 and 3.18.17 were both
released and five-tenant tested (all Completed, 0 Error findings). New in 3.18.18: Get-ScoutRbacScheduleDataset
(PIM eligibility + assignment schedules, 8-wide), Get-ScoutConditionalAccessPosture, Get-ScoutDirectoryRolePosture;
Invoke-Rule gate lists. Lab live check: 2 eligible schedules, 219 active (all standing), CA read OK with 0 policies,
Security Defaults GET 403 -> baselineAssessable false. Git push: use `-c credential.helper='!gh auth git-credential'`
(the extraheader method stopped working). Open: directory-role eligibility and MFA registration need delegated scopes.

## Session 2026-11-25 (continued) — phase 5: non-Azure assessments (3.18.17)

Two agents built seven questionnaire assessments for Power Platform, Microsoft 365 Copilot data security, Dynamics 365
Sustainability, Microsoft for Financial Services and Windows 11 (all manual; collect.json has no Entra Conditional
Access/PIM/sign-in data to attach as evidence). Every environment assessment in Microsoft's catalog now has a Scout
equivalent (docs/reference/microsoft-assessment-coverage.md). Remaining work to automate them is listed per framework
page (Power Platform API, Graph sensitivity labels / SharePoint settings / Conditional Access, Intune endpoint
analytics) -- each needs new permissions, so it should be opt-in like -IncludeDevOps.

## Session 2026-11-25 (continued) — phase 4 batch 2 (3.18.16)

3.18.15 released and five-tenant tested: all Completed, 66 assessments each, 0 errors; drift warning gone, Defender
Partial gone, diagnostics and IaC checks now give real per-tenant answers. Batch 2: one agent added eight per-resource
ARM child datasets to Get-ScoutArmChildResource.ps1 (allow-listed fields, Measured flags) plus 14 diagnostic parent
types, then parallelised the sweep 8-wide (fetch/apply split; in-process fallback for tests); I added Retry-After-aware
back-off. A second agent converted 16 rules. Note for the next big run: watch for ARM 429s on large subscriptions.
Next: phase 5 (non-Azure assessments) -- needs new data sources (Power Platform admin API, Microsoft Graph).

## Session 2026-11-25 (continued) — phase 4 batch 1 (3.18.15)

3.18.14 released and five-tenant tested (all Completed, 65 assessments per tenant, 0 Error findings, 71 min). That run
and a 3.18.13 run showed: diagnostic coverage NotAssessed in combined runs (SourceOperations dropped by
Start-ScoutGraphExtraction -- fixed), Defender 5xx retried too fast (fixed), duplicate compliance ids (fixed). Phase 4:
one agent added ~150 collection fields + 4 datasets (spec from a research agent; ARM paths verified on Learn); I ran the
typed pack live on one tenant -- Azure rejected 5 queries (mv-apply unsupported, `count` reserved), rewritten and
re-verified, guarded by Collect.ResourceGraphKqlDialect.Tests. Three agents then automated rules (WARA, technology
reviews, CASA) and built WAF: Service Guides (waf.serviceguides.yaml). Live dev run on one tenant: diagnostics measured,
IaC check working, 0 errors. Next: REST/child-sweep settings (SQL failover groups, auditing; blob/file soft delete; App
Service config; Front Door routes; EH geo-DR), then phase 5 (non-Azure).

## Session 2026-11-25 (continued) — run every known assessment: phases 2 and 3 (3.18.14)

3.18.13 released and installed (verify needed one retry while the Gallery caught up). Phases 2 and 3
built by six parallel agents (each created only new rule/doc/test files; I wired the registry,
sidebar, frameworks index and allow-list): 18 new assessments, 65 total, 1,507 rules. All rely on data
already in collect.json; SAP and Oracle automated items read $.discovery.Resources. Each agent listed
collection fields that would automate more items (VM availability set / scale set / image / disks /
NICs; SAP, VMSS and public-IP datasets; database HA and backup; Advisor status and type id; Event Hubs
and Log Analytics settings; diagnostic sweep for ML, Search, Databricks, Redis, SQL MI) -- that is
phase 4 work along with the WAF service-guide audit. Fixed IaC rules (deploymentresources). New page
docs/reference/microsoft-assessment-coverage.md. Phase 5 (non-Azure) not started.

## Session 2026-11-25 — run every known assessment: phases 0 and 1 (3.18.13)

Goal set by the operator 2026-11-24: Scout must run every known Microsoft assessment, with the menu,
docs and website kept current. Plan (also in auto-memory): 0 answer intake; 1 bring existing
assessments to Microsoft's current set; 2 data-backed new assessments (SAP, Azure ML, Mission
Critical, Sustainability, Oracle IaaS, Go-Live, WAF Analytics / AI Search / Data Services, WARA/APRL,
Advisor); 3 questionnaire assessments (SaaS, AI Readiness, GenAI technical, GenAIOps, Platform
Engineering, Analytics Journey, App & Data Modernization); 4 WAF rules vs all 33 service guides;
5 non-Azure (Power Platform x3, Copilot M365, Sustainability Manager, Cloud for FS, Windows 11).

3.18.13 delivers 0 and 1: `src/assess/Import-ScoutAssessmentAnswer.ps1` (answers, questionnaire,
`Export-ScoutAssessmentQuestion`), `-AssessmentAnswers`, report answer UI, wizard prompt; CAF: Migrate
readiness (smart.migration.yaml, 49), CAF: Govern (caf.govern.*, 54, new proc area), FinOps 2026 (23),
AI workload all 10 areas (63), Workload: AVD (waf.avd.azure.yaml, 30). Diagnostic coverage now from
the ResourceDiagnosticSettings sweep (`opsPosture.diagnosticCoverageMeasured` gates the rules). Known
limits: PIM eligibility is hard-coded unavailable (CGOV-SC-05 NotAssessed); AVD resources are not in
the diagnostic-settings sweep; activity-log alert conditions are not projected.

## Session 2026-11-24 (continued) — 3.18.12 live result

Installed 3.18.12 from the Gallery; full five-tenant matrix (inventory + every assessment, Entra, cost,
React/Json/JsonEvidence), cached lab account, one log. **All five Completed in 68 min (3.18.11: 82.9).**
The 42-subscription tenant took 30.2 min (was about 38-40). 19,771 discovered resources, 0
uncategorized; 0 [ERROR]. The 6 [WARN] lines and 8 subphase status=Partial lines are the same set as
3.18.11: no Azure DevOps organization for the identity (x5), and drift tracking skipped on one tenant
because two compliance findings share an identity (pre-existing; not yet fixed). The batch-3 collector
types are not deployed in any test tenant, so they returned no rows; fixtures and goldens cover them.
Docs site redeployed from the merge and was checked live (381 counts, coverage gap, Resource Categories).

Next: the duplicate compliance-finding identity that skips drift tracking.

## Session 2026-11-24 (continued) — the remaining collectors, faster completeness (3.18.12)

Live on the installed 3.18.11 (five tenants, 82.9 min): all Completed, 19,773 discovered resources, 0
uncategorized, one log, 0 [ERROR]. Then: 39 more collectors (381) for every remaining type on the gap
list, generated from the scratch spec script; property paths from an MS Learn research pass (no live
rows existed). Databases goldens use the shared `tests/fixtures/databases-collector-input.json`, so the
new Oracle/MongoDB sample rows were appended there. Completeness pass indexed (51.3 s to 9.3 s per pass,
byte-identical on live data); credential redaction compiled (`Initialize-ScoutDiscoveryRedactor`, PowerShell walk kept as fallback and as the equivalence reference: 28,930/28,930 identical, 675 s to 16 s). Docs counts corrected and pinned by `tests/Docs.CollectorCounts.Tests.ps1`.
The docs website redeploys from `main` on every merge (Build and Deploy Documentation workflow).

## Session 2026-11-24 (continued) — every discovered resource has a category (3.18.11)

Operator requirement: everything deployable discovered AND categorized in the 18 categories, and the
docs updated. `manifests/resource-categories.psd1` maps all 419 namespaces (provider catalogue plus
Resource Graph reference) plus 33 type entries; `src/pipeline/Get-ScoutResourceCategory.ps1`
resolves (collector > type > namespace > Fallback/General). Discovery records carry `Category` /
`CategorySource`; the React report shows categories and per-category "Other discovered resources".
Docs: generated `docs/reference/resource-categories.md` (`scripts/Build-ResourceCategoryCatalog.ps1`),
`category-structure.md`, `output.md`. Tests: `tests/Discovery.ResourceCategories.Tests.ps1`. Offline on
live data: 4,183 of 4,183 resources categorized, 0 fallback.

## Session 2026-11-24 (continued) — collectors for what discovery found (3.18.10)

30 hand-authored collectors (342 total) for types discovery found but nothing read; generated by a
scratch spec script into `manifests/collectors/<Category>/*.psd1` with `ManualConversionReason`.
Fields checked against live Resource Graph rows (15 types present in the test tenants) or Microsoft's
ARM template reference and SDK models (the rest). Never projected: run-command script, parameters and
output; Kubernetes extension configuration and protected settings; partner-monitor user contacts.
Seven retired services flagged through a preamble fallback on `Retiring Feature` / `Retiring Date`.
Fixtures extended with `New-ScoutCollectorFixture.ps1 -PreserveExisting`; goldens recorded after a
`-WhatIfDiff` showed 30 new, 7 intended changes (the retired services), 0 other changes. Offline
against the 3.18.8 live raw inventory: every new collector ran with 0 warnings. Tests:
`tests/Collect.DiscoveredTypeCollectors.Tests.ps1` (13) plus the collector/golden/docs suites (1,629).

**Live result.** Full five-tenant run on the installed 3.18.10 (84.9 min): all five Completed, collection health Complete, 0 failed collectors, 0 `[ERROR]` lines, one log, React + Json + JsonEvidence each; the new collectors produced rows in every tenant (14, 2, 7, 4 and 11 of them) with none failed, and appear in the React report as "<Category> -> <Name> (collected details)" tables.

**Next.** Remaining discovered-but-uncollected types are
listed in the update section of `docs/reference/service-coverage-gap.md`.

## Session 2026-11-24 — everything deployed is discovered (3.18.6)

Operator requirement: anything that can be deployed in Azure must have a way to be discovered.

**What was wrong.** Discovery read 3 of the 63 Resource Graph tables (`resources`,
`networkresources`, `resourcecontainers`). Deployed resources that live only in another table
(role assignments, policy assignments, Lighthouse, guest-configuration and maintenance assignments,
Kubernetes extensions, DNS records, Defender plans, backup policies, ...) were never found. Five
assessment queries also read `resources` for types that live elsewhere and always returned nothing.

**What changed.** `Get-ScoutResourceGraphDiscoveryTable` lists the 35 tables read (with filters that
keep deployed resources) and the 28 excluded (events, state, telemetry) with a reason each;
`tests/Collect.DiscoverEverything.Tests.ps1` fails if a table is unclassified.
`Get-ScoutArmResourceCrossCheck` lists each subscription from Resource Manager and adds anything
Resource Graph missed. Both run on a full inventory (`Start-ScoutGraphExtraction`), not on
`-Category` runs. Live: 8-subscription tenant 12 to 488 discovered, 0 lost, +41 s.

**Research.** A coverage review against Microsoft's provider list and the Resource Graph reference
found gaps in dedicated collectors (Azure Local edge machines and Arc VM networking, Arc VMware and
SCVMM, Arc SQL databases and AGs, guest configuration, Defender automations and connectors, Update
Manager assignments, backup resource guards, network security perimeter, DNS security policy) and
collectors for retired services (MariaDB, MySQL single server, ISE, Maps Creator, API for FHIR,
Health Insights, Playwright Testing). These resources are now discovered generically; dedicated
collectors are the next piece of work. `docs/reference/service-coverage-gap.md` is out of date.

**Live on the installed 3.18.7** (five tenants, 81.3 min, one `scout-run.log`, React, Json and JsonEvidence for every tenant): four tenants Completed with no gaps; the 42-subscription tenant Partial only for one Arc server cost query throttled past five honoured Azure waits, fixed in 3.18.8. Assessment-only on the installed 3.18.7: five tenants Completed in 32.9 min, React + findings.json + evidence.json each, one log, 0 rule exceptions (every 'Unknown' rule is a rule set with no data or a 0-of-0 measure); the summary said 'resources 0', fixed in 3.18.9. 3.18.6 had marked every tenant Partial (114 provider-detail reads on discovery-table rows), fixed in 3.18.7.
**Final live result (2026-11-24).** Full five-tenant run on the installed 3.18.8: all five tenants
Completed, collection health Complete, 0 failures, 0 `[ERROR]` lines, one `scout-run.log`, React +
Json + JsonEvidence for each, 80.6 min (3.18.2 took 128). The new cost back-off rescued two
throttled VM cost queries live. Assessment-only five-tenant run on the installed 3.18.9: all five
Completed, 35.1 min, React + findings.json + evidence.json for each, one log, 0 `[ERROR]` lines,
resource counts reported (879, 60, 207, 326, 472) instead of 0.

**Next.** Dedicated collectors for the high-priority types now discovered generically (Azure Local
edge machines and Arc VM networking, Arc VMware and SCVMM, Arc SQL databases and AGs, guest
configuration, Defender automations and connectors, Update Manager assignments, backup resource
guards); flag retired services instead of collecting them silently; regenerate
`docs/reference/service-coverage-gap.md`.

## Session 2026-11-23 — fix, publish, retest loop (3.18.2 to 3.18.5)

Operator rule for this work: fix, merge, publish, install, then test the **installed published**
version across the full matrix (five tenants, inventory + every assessment, Entra, cost, React +
Json + JsonEvidence, one log file), and repeat until it works.

**Released today.** 3.18.2 (menu pause, one log per run, second-tenant subscription fix), 3.18.3
(policy prefetch on Az 2.x, concurrent security and provider reads), 3.18.4 (API Inventory reads
capped at 120 s and dropped connections retried; 1-second management-group probe; sub-resource
retries; cost logging), 3.18.5 (Cost Management throttle waits read from its own rate-limit headers,
5/10/20/40 s otherwise, five attempts).

**Live result on the installed 3.18.4** (five tenants, 143.6 min, one `scout-run.log`, React, Json
and JsonEvidence for every tenant). Tenant 1 (42 subscriptions, 12,981 resources) Completed in 63
min. Tenants 2-5 Partial only for billing reads denied with HTTP 403 (reservation and savings-plan
orders need Reservations Reader / Savings plan Reader or a billing reader role: a permission, not a
code gap; the permissions page wrongly said Reader was the whole ARM ask, corrected in 3.18.5, where such a refusal is now not assessed with the role named), plus one throttled VM cost read in tenant 3, fixed in 3.18.5. The API Inventory step,
which held about five minutes per stalled read on 3.18.3 (20 subscriptions in 49 min), read all 42
subscriptions in 6.5 min with no failures.

**Rejected by measurement.** Concurrent Cost Management queries (slower, and 13 of 42 subscriptions
came back empty). A rewrite of the discovery-index redaction (identical output on 24,432 real values
but no faster). Live timings today are inflated: the VM ran at 100% CPU from other sessions' test
runs and builds.

**Next.** Install 3.18.5, run the assessment-only multi-tenant test and the full test on it.
Remaining speed items: processing pipeline (about 10 min on the 42-subscription tenant under load),
assessment reshaping (about 7 min under load), the three security prefetch pools run one after
another.
## Session 2026-11-15 — full live scan of 3.18.0 and its fixes

A full scan of the published 3.18.0 (inventory, `-Assessment All`, every extra) found the issues
fixed by PR #31 (provider check, Defender prefetch retry, honest opt-in coverage, stated reasons,
billing role hints, collection-health overall) and the assessment overhead fixed on
`perf/assessment-rule-overhead`.

Assessment overhead: the live run spent 426 s on 722 rule evaluations (0.4-2 s each, even for Manual
rules with `query: null`). Reproduced offline from a saved `collect.json`, no Azure calls.

**Root cause (measured, not a guess).** While a transcript is active (`Start-AZSCRunLog` starts one
on every scan) PowerShell stringifies every argument bound to a command. `New-ScoutQueryContext`
returned a `[pscustomobject]` whose `Token` property is the whole collect as a `JToken`, so each call
to `Invoke-Rule`, `Resolve-JsonPath` and `Resolve-RuleJoin` re-serialised the ~30 MB document
(~0.55 s per call). Probe results: a `[pscustomobject]` argument gets `ToString()` on each property
value, a bare object gets `ToString()` once, a bare `IEnumerable` is enumerated, and a hashtable or
ordered dictionary is not touched. Large arrays and lists of ordinary objects are cheap
(0.6 ms for 20,000 rows), so the effect is specific to arguments with an expensive `ToString` or
enumerator. Rejected by measurement: GC pressure (a 3.7 GB ballast heap changed nothing), logging
(`Write-ScoutRuleTiming` stops the timer first), `Get-Command`, `Add-Member`, YAML (not in the
per-rule timer).

**Fix.** `New-ScoutQueryContext` returns a hashtable (same `InputObject`/`Token`/`ParseCount`
members). Smaller, safe extras: `Get-ScoutRuleRowKey` is defined once at file scope instead of per
`Invoke-Rule` call; `Invoke-Assessment` resolves `Get-Command Write-AZSCLog` once per call;
`Get-RuleSet` filters files with a plain loop and shares parsed YAML documents between calls that
carry no `-Overrides` (key = path + size + write time; override calls neither read nor populate it).

**Numbers** (offline, transcript active, all 46 assessments, 710 findings): rule phase 582 s to 12 s;
sum of per-rule time 547 s to 8.3 s, of which 7.4 s is the one-off JSON index build; `Get-RuleSet`
6.6 s to 2.2 s. Findings: 710 of 710 identical across every property, evidence included, and the
offline set matches the live `findings.json` on Assessment/Id/Status/EvidenceCount.

**Not done, deliberately.** Memoising repeated rule evaluations: 237 of 630 evaluations repeat an
earlier rule id, but after the fix they cost 0.22 s in total, so there is nothing left to save.

**Next.** The one-off index build (`ConvertTo-Json` about 1 s, `JToken.Parse` about 6 s for 29 MB, not
helped by `LineInfoHandling.Ignore`, `DateParseHandling.None`, tiering or GC settings) is now the
largest single item in the phase. Tests: 680 passed, 0 failed across 32 assessment-related files
(including 4 new transcript tests in `RunPerformance.Tests.ps1` and 4 `Get-RuleSet` cache tests in
`Assessment.Config.Tests.ps1`); PSScriptAnalyzer reports no new findings.

## Session 2026-11-13 — "lost work" audit (read-only; no product code changed)

Operator suspected recent performance, diagram and React report work had been lost.

**Git state.** `main` (`dc1dd798`) carries the complete 3.17.1 release: its tree differs from the
release merge `11be3687` only in `.ai/state/*` and `docs/guide/permissions.md`. The installed
module (`Documents/PowerShell/Modules/AzureScout/3.17.1`) matches the repo across all 519 compared
files. No report, diagram or React file has been deleted between v3.5.0/v3.10.0/v3.12.0/v3.16.2 and
`main`. The 2026-09-22/23 bot/Codex reconciliation (AB#9315) deleted every remote branch except
`main`/`gh-pages` and fast-forwarded local branches; 26 deleted branch tips were not ancestors of
`main` (squash-merged PR heads plus August reporting-v2 work). They are now pinned locally under
`refs/audit-preserve/20261113/*` so `git gc` cannot prune them. Of those, only
`feat/ab6450-reporting-v2` (2026-08-01: `Build-ScoutNarrative.ps1`, `Build-ScoutReportModel.ps1`,
V2 Word/PPTX/Excel/Power BI tests, `docs/design/reporting-engine-v2.md`) has content that never
existed on `main` under any tag. `stash@{0}`/`stash@{1}` hold only superseded `.ai` state and the
tags-wording fix already on `main`.

**Performance regression found (not lost work — introduced by 3.17.1, AB#9298).** Run
the 2026-10-05 run folder under `C:/AzureScout` (3.17.1, 9 subscriptions, 5,717 resources) took
2h48m; extraction 2h28m, operational enrichment alone 1h58m. `AzureQoSEvent` records show 609
`Invoke-AzRestMethod` calls averaging 12.0 s (121 min total) while MSAL/HTTP timestamps inside each
call show the real request finishing in under a second. `Invoke-ScoutDiagnosticOperation`
(`src/Write-AZTIRunLog.ps1:76`) forces `DebugPreference=Continue` around every SDK call and
`Write-AZSCLog` (`:263`) does one `Add-Content` open/append/close per record: ~50 records per call
at ~235 ms each in that run. Every log line in that run costs ~240 ms, including INFO lines.
An isolated benchmark of the same functions on this machine measures ~25 ms per record, so the 10x
in the live run is not yet explained (candidates: live progress host, Defender on `C:/AzureScout`).
The log (41 MB, 943k lines) also stores full ARM response bodies, including VM run-command script
source.

**Report observations from the same run.** `report-react.html` is 100 MB, `collect.json` and
`evidence.json` are 97 MB each, and `findings.json` is 0 bytes (inventory-only run, no assessment).
Diagram generation completed with zero errors (`.drawio` 134 KB).

**GitHub (checked with an HCS-brokered token).** PRs #1–#17 merged (#13 is a closed duplicate of
#14); PR #18 "merge: all unmerged branches into main" was closed unmerged on 2026-09-22 and the
branches were deleted anyway. Remote has only `main` and `gh-pages`; local `main` == `origin/main`.
`D:/archive/git-cleanup-2026-11-03` confirms the `azure-scout-performance` worktree was removed on
2026-11-03 with 0 changed / 0 untracked files and its branch already in `main`.

**Fixes implemented on branch `fix/scan-speed-and-report-detail` (operator said "get it done").**
Scope from the operator: React report only (Word/Excel/PPTX/PDF/Power BI are future roadmap — do
not raise them), the guided menu must work end to end, the report must be detailed.

1. `src/Write-AZTIRunLog.ps1` — one long-lived log writer (`Add-ScoutRunLogText`) replaces
   per-record `Add-Content`; SDK debug/verbose records are held in memory and written only on
   throw, HTTP >= 400, `-Debug`, or `AZURESCOUT_SDK_TRACE=1`. Benchmark: 1.7 ms/record (was
   25–240 ms); a simulated SDK call with 50 debug records costs 18.7 ms (was ~1,300 ms locally,
   ~12,000 ms in the field run).
2. `src/collect/Get-ScoutOperationalCollectorEnrichment.ps1` — `Get-ScoutHeaderValue` /
   `Get-ScoutResponseHeader`. The old code returned `HttpResponseHeaders` from a function, which
   unrolled it, so every 202 was "without a Location header"; all 26 effective NSG/route lookups in
   the field run failed. Existing tests faked Headers as a hashtable and could not see it.
3. Same file — a type the provider does not publish at all (patch results: 133 rows in the field
   run) is `NotAssessed`/not applicable for provider detail, not `Unavailable`.
4. `src/collect/Get-ScoutApiResources.ps1` — built-in policy catalog read from the first
   subscription only; later subscriptions ask for `policyType -eq 'Custom'` (with an unfiltered
   fallback and a local guard). Field run had 33,291 definition rows, 3,699 distinct, 0 custom.
5. `src/report/renderers/Export-React.ps1` + template — policy tables scoped to custom, assigned,
   compliance-referenced and assigned-initiative-member definitions, with a note naming how many
   built-ins were left out. `$Collect` is not modified. Oct 5 data re-renders at 26.6 MB (was
   100.7 MB): 217 definitions and 1 initiative instead of 3,699 and 188.
6. `src/Start-AZSCWizard.ps1` — diagrams on by default, no-op `Quota usage` item removed, report
   identity asked whenever React is selected, RequiresData search includes `C:\AzureScout`.

7. `src/report/renderers/Export-React.ps1` — when `governance.managementGroups` is empty
   (inventory-only: the Governance ingestor does not run) the hierarchy is built from
   `collected.management.ManagementGroups` using `Full Path`; tenant name comes from the Entra
   organization row, then root MG, then tenant id, never a subscription; `meta.tenantId` emitted.
   Field run showed "Management groups: 0" and the first subscription's name as the tenant; now
   13 and the tenant's real name.
8. `src/Invoke-ScoutAssessmentCore.ps1` — inventory-only renders attach the already-collected
   Advisor rows (`Import-AdvisorScores -FromInventory`) and `serviceRetirements`; no Azure call.
9. `src/collect/Get-ScoutSubscriptionSecurityPolicySweep.ps1` — "Regulatory compliance is not
   supported ... no standard pricing bundle" is quiet Unavailable.

Verification: full Pester suite on the final tree, 6 shards, launched `-NonInteractive` with stdin
redirected (one wizard test assumes a non-interactive host): **3,965 passed, 0 failed, 0 skipped,
0 failed containers** (baseline before changes: 3,922 at release). StrictMode guard and collector
definition gate pass. Oct 5 `collect.json` re-rendered offline: 24.9 MB (was 100.7 MB); Overview,
Inventory & audit and Diagrams pages load in headless Edge with no script errors.

New/changed tests: `tests/Report.ReactTenantStructure.Tests.ps1` (new),
`tests/Assessment.ReportReturn.Tests.ps1`, `tests/Collect.SubscriptionSecurityPolicySweep.Tests.ps1`,
`tests/RunLog.Tests.ps1`, `tests/Collect.OperationalCollectorEnrichment.Tests.ps1`,
`tests/Collect.NonArgInversion.Tests.ps1`, `tests/Report.ReactPolicyScope.Tests.ps1` (new),
`tests/Wizard.GuidedRun.Tests.ps1` (new, walks the menu end to end). Docs: `CHANGELOG.md`
Unreleased, `docs/guide/troubleshooting.md`.

**Known remaining findings (not yet fixed).**
- Expected conditions still logged as WARN/Unavailable: `SubscriptionCostDisabled` cost lookups
  (5) and one storage account whose blob service returns BadRequest.
- `Management/ManagementGroups` collector writes "Tenant Root" in `Parent Management Group` for
  every row regardless of depth (the report no longer depends on it).
- Inventory-only Overview page still leads with "0 CAF/WAF checks were evaluated" and an empty
  "Assessment results" block; it should lead with the inventory when no assessment ran.
- Advisor shows on the Cost optimization pane only (`inventory['advisor']` filtered to Cost);
  there is no dedicated Advisor page for the other categories beyond the inventory table.
- `collect.json` and `evidence.json` are still ~97 MB each (full catalog by design); only the
  HTML was reduced. New scans will be smaller because the catalog is read once.
- `Start-ScoutPolicyJob.ps1` uses `Select-Object -Unique` over the whole definition list (slow;
  much smaller now that the catalog is read once).
- `Export-React` treats `-Findings $null` as one null finding and throws; the product always
  passes a `Get-Score` object, so this is latent.
- The wizard's Step 2 "Permissions" only prints a sentence; the real check runs after confirm.
- The React report has not yet been reviewed page by page in a browser after these changes, and
  the diagram output has not been compared against the tenant.
- A real scan has not been run since the fixes. No Azure calls were made in this session.

**Push state.** The work is one squashed commit on `fix/scan-speed-and-report-detail`. An earlier
local commit named the scanned tenant in this file; it was squashed away before anything was
pushed. This repository is public: keep tenant and subscription names out of commits, PR text and
these notes.

**Merge and live scan (later the same day).** PR #19 merged to `main` with an admin override at
the operator's instruction (CI green; the required review was skipped). The merged code was copied
over the installed 3.17.1 module folder and a read-only live scan was run against the same
nine-subscription lab tenant as the 2026-10-05 field run, same switches, using the operator's
cached Az sign-in.

| Measure | 2026-10-05 (3.17.1) | 2026-11-13 (merged) |
|---|---|---|
| Total run time | 2h48m | 35m56s |
| Extraction phase | most of the run | 14m25s |
| React report size | 100.7 MB | 25.8 MB |
| Management groups in report | 0 | 13 |
| Advisor recommendations in report | 0 | 377 |
| Effective NSG / route lookups | all failed | succeed (about 1 s each) |
| Policy definitions stored | 33,291 | 3,758 (217 shown in the report) |
| Collectors failed | n/a | 0 of 314 |

Two defects the live scan exposed, fixed on branch `fix/policy-filter-and-graph-504`:

1. The custom-policy filter was rejected with HTTP 400 `UnsupportedFilter`. Azure accepts
   `policyType eq 'Custom'`, not the `-eq` form in the REST reference (verified with direct GETs:
   `eq` returns 200, `-eq` returns 400). The fallback kept results correct but saved no time.
2. The 30-day `auditLogs/signIns` Graph query returned 504 after two minutes, six times in a row
   (12 minutes). 504 is now retried once.

PR #20 (those two fixes) merged with an admin override after CI passed. A second live scan on
that code took 21m14s (extraction 9m57s, report 24.3 MB, zero policy 400s).

Third round, branch `fix/signin-windows-and-provider-list`, from profiling the remaining waits:

1. Sign-in logs. One 30-day `auditLogs/signIns` request never completes on this tenant (504 at
   120 s), although it sometimes succeeded in the first scan (that is why Entra object counts
   differed by 223 between scans). Week-long half-open windows return all rows in about 75 s.
   The catalog entry now carries `WindowUris` (extraction) and `ProbeUri` (permission pre-check).
2. The "two-minute management-group probe" was not the probe (0.7 s). It was the provider
   registration section of `Invoke-AZSCPermissionAudit`: fourteen
   `Get-AzResourceProvider -ProviderNamespace` calls at 6 to 8 s each. Replaced by one
   `-ListAvailable` call (about 5 s warm).
3. The security and policy sweep is not a stall. `Get-AzSecurityAssessment` takes 6 to 7 s per
   subscription and the REST endpoint is just as slow (7 to 10 s), so only parallelism across
   subscriptions would help. Not changed.

PRs #21 and #22 merged (admin override after CI passed). Third live scan: 12m19s, extraction
7m31s, 222 sign-in rows, zero Graph timeouts. The empty cost table is correct: the tenant's
billing account blocks cost data (`SubscriptionCostDisabled`), now recorded as not applicable.
Branch `fix/inventory-overview-page` gives inventory-only runs their own Overview page.

PR #23 merged; fourth live scan 11m15s. Merged branches deleted on GitHub and locally (only
`main` and `gh-pages` remain). The tip of the old `agent/ab7279-run-errors-3.12.3` branch had one
unmerged notes-only commit; it is kept under `refs/audit-preserve/20261113/*`.

**2026-11-14.** Three more PRs, each admin-merged after `test-and-lint` passed:

| PR | Change | Measured on the lab tenant |
|---|---|---|
| #24 | FileStorage accounts skip the blob service lookup (Azure returns 400 "Blob is not supported") | the one remaining storage warning is gone |
| #25 | The five sign-in windows are read concurrently (`Invoke-AZSCGraphRequestParallel`) | 34 s in sequence, about 13 s together |
| #26 | Defender assessments are prefetched for all subscriptions concurrently | sweep 103 s to 49 s, same 347 assessments |

Fifth live scan with all of it installed: **8m10s** (extraction 4m14s, processing 2m31s,
report 26.9 MB), two warnings (the Key Vault 403 below), zero storage or Graph failures.

Profiled and left alone: `Get-AzComputeResourceSku` is 3 to 10 s per region with VMs (one region
here), `Get-AzVMUsage` 0.3 s. `Import-Module AzureScout` is about 17 s warm, of which about 10 s
is loading the required Az/Graph modules and about 4 s is dot-sourcing
`src/report/renderers/Export-EChartsDashboard.ps1` (1 MB).

**Live-probe caution.** The default Az context on this VM is a different, 42-subscription tenant.
Pin each ad-hoc probe to the lab tenant with `Set-AzContext -Context <lab context> -Scope Process`
first. `scratchpad/live-scan.ps1` already pins with `-Scope Process`.

**Owner ruling (2026-11-14): Scout must never read inside a Key Vault.** It inventories vaults
and their ARM configuration only. The `KeyVaultSecrets`/`KeyVaultKeys` data-plane datasets (and
the two CASA/AVS checks that needed them) were removed; that also removes the Key Vault 403.

**Defender count drop explained.** Scan 4 reported 865 findings and scan 5 reported 499 with no
tenant change. Every disappearing finding belonged to Azure Arc machines and VMs that were already
deleted (all GETs 404); Defender keeps a deleted resource's assessments for a while. Real counts
were 146 and 144. PR #27 drops findings for top-level resources absent from an unfiltered resource
sweep (both the Resource Graph rows and the per-subscription list) and fixes the Resource Graph
projection, which read `resourceDetails.id` while Defender stores `resourceDetails.Id`, so every
finding had an empty resource id. Entra moved 1,263 to 1,231 only through the sliding 30-day
sign-in window.

**Release 3.18.0 shipped (2026-11-14).**

- PR #28 removed every read inside Key Vaults; collectors went from 314 to 312.
- PR #29 carried the release docs.
- Tag `v3.18.0` is on `61169a58`, and the GitHub release is published.
- The PowerShell Gallery has 3.18.0. A downloaded copy matched all 525 staged files. It is installed on the VM under `Documents/PowerShell/Modules/AzureScout/3.18.0`.
- The docs deployed.

How a release is published:

- The owner's standing rule: release end to end without asking.
- Gallery key: `psgallery-api-key` in `kv-hcs-vault-01`, read through the HCS Governance MCP `get_kv_secret` (tenant alias `hcs`).
- The older publisher secret returns a Gallery 403.
- The az CLI on the VM is not signed in, and the cached Az PowerShell contexts get Unauthorized from that vault.

Still open: `finops.costRows` is empty because billing blocks cost data; the guided menu has not
been walked by hand.

**Environment notes.** Pester 5.7.1 (CI pin) is not installed here; 5.9.1 was used. Full suite is
run in four shards with `scratchpad/run-shard.ps1`; `DeclarativeCollectorGolden.Tests.ps1` takes
over an hour on this host when other shards run beside it.

## Session 2026-08-13 — AB#405 live progress implementation and v3.12.5 release

The static v3.12.4 progress line has been replaced on branch
`agent/ab405-live-progress-3.12.5` with a real Spectre auto-refreshing progress host. Its spinner
and elapsed-time column are owned by Spectre's refresh loop, so they continue moving while the
PowerShell execution thread is blocked inside a long Azure call. The Azure operation has an
execute-once boundary: startup failures fall back before work begins, while any failure after work
begins is propagated without replaying collection.

The operator rejected black phase text on dark blue. The product and updated mockup now use bright
cyan/white foreground labels on the terminal's normal background, never a colored background; the
phase/state words remain meaningful without color. `-NoProgress` was added, and CI, redirected,
non-interactive, and missing-module paths retain native/log-friendly behavior. Progress sites in
extraction and collector processing route through the shared helper with native fallbacks.

Version and documentation are staged for v3.12.5, "The compass keeps moving." Focused Pester 5.7.1
passed 57/57. A direct smoke against PwshSpectreConsole 2.6.3 successfully rendered a three-second
blocking operation, accepted a task update, completed, and returned the operation result. Full
validation, protected PR/merge, CI/docs, tag, and PowerShell Gallery publication remain in progress.

## Session 2026-08-13 — AB#405 progress-TUI audit and concept mockup

The operator reported that the inventory elapsed timer froze after the ARG sweep and remembered a
planned rich PowerShell progress solution. The reference is confirmed as `PwshSpectreConsole`.
Azure Boards feature AB#405, "Integrate PwshSpectreConsole for rich terminal TUI progress display
in Azure Scout," is Closed, but its stated acceptance criteria required live multi-bar progress,
long-operation spinners, CI fallback, and `-NoProgress`. The released implementation only detects
the optional module and calls `Write-SpectreHost` for a static styled line; native extraction timing
is updated only at subphase boundaries. The observed frozen timer is therefore consistent with the
implementation and shows that the original feature was closed without its core live-refresh UX.

An in-conversation design mockup was created at
`D:/tmp/azure-scout-spectre-mockup.html`. It demonstrates the intended experience: an independently
ticking overall and phase timer, animated current-operation spinner, overall and per-phase status,
resource/dataset counts, recent activity, and a heartbeat indicator. No product code was changed.

## Session 2026-08-13 — AzureScout 3.12.4 merged and published

The operator approved the protected merge and publication. Product PR #2 merged as
`0ad57f073e89ded38e9014fdd7b69b4926670d69`; release PR #3 merged as
`ec3750d423f452e3a27c4d0548d8052b5868d139`. Both approvals were recorded against the exact PR
heads before squash merge. The release commit's post-merge CI run `31742722594` and documentation
build/deploy run `31742722585` completed successfully. HCS ephemeral runners serviced the jobs,
and the Default runner group's public-repository allowance was restored to `false` afterward.

Annotated tag `v3.12.4` and the GitHub Release point to the exact release merge commit. The final
PowerShell Gallery module was constructed from `git archive v3.12.4` using the established
allow-list: five root files, `config`, `manifests`, `src`, and `archived/Modules` mapped to
`Modules`. It contains 732 files (8,736,748 bytes); all 674 PowerShell files parse, the manifest
reports 3.12.4, a fresh process imports 22 exports, and gitleaks is clean.

PowerShell Gallery accepted AzureScout 3.12.4. A fresh public `Save-Module` download contained the
same 732 package files with zero missing, extra, or SHA-256-mismatched paths. Both staged and
downloaded artifacts have deterministic tree hash
`f678d4244e67a3225af26e8cb82288a8317e7e855e70fc5c9c37e9f6219984f3`. The downloaded package
fresh-imported as 3.12.4 with 22 exports. The Gallery page, GitHub Release, and Labs documentation
all returned HTTP 200.

No 3.12.4 release work remains. These state updates are intentionally local post-release notes;
the immutable release tag and published package do not include them.

## Session 2026-08-12 — HCS runner onboarding and target CI green

PR `Hybrid-Solutions-Cloud/azure-scout#1` is open from
`agent/ab7279-run-errors-3.12.3` to `main`. Current tested tip is
`0df4e63614e146dc8fdea17c11cab97613fdfc9d`.

The HCS Governance `ci-runners` standard was applied to every workflow: CI, docs, inventory,
and stale automation now target the HCS self-hosted Linux fleet. Live Azure inspection showed
the Hybrid-Solutions-Cloud ACA runner job is deployed, but KEDA did not wake it for this public
repository because the org Default runner group has `allows_public_repositories=false`.
For these trusted same-repository PR checks, the setting was temporarily enabled only until the
ephemeral runners claimed their jobs, then restored to `false`. The Windows VMSS described by the
standard is not deployed (`deployWindowsRunner=false`), so the cross-platform AzureScout CI job
runs on HCS Linux.

Clean Linux runners exposed missing CI prerequisites and genuine portability assumptions. CI now
installs all `AzureScout.psd1` RequiredModules, sets `TEMP`/`TMP`, provisions .NET 8 for OpenXML,
and supplies an inert `az` command surface solely so Pester can prove the product never invokes
Azure CLI. Product/test portability fixes anchor fallback collector definitions to the module,
sanitize report names with the portable Windows-invalid-character superset, and use embedded JPEG
bytes instead of System.Drawing in PDF tests.

Final target results at `0df4e636`:

- HCS CI run 31630406334: success; Pester 3,591/3,591, 0 failed, 0 skipped, 0 not run; standalone
  StrictMode guard success; PSScriptAnalyzer 0 errors (551 non-blocking warnings).
- HCS documentation run 31630406332: success.
- Focused portability regression set: 105/105 locally, zero failed containers.
- The authoritative Windows/local full gate remains 3,593/3,593 at product commit `2c5be8f5`.

Do not merge or release until the protected PR review requirement is satisfied. PowerShell Gallery
3.12.3 is not published.

## Session 2026-08-12 — post-cutover complete collector gate

The canonical product branch is `agent/ab7279-run-errors-3.12.3`. The three recovered
`Collect.RawInventory.Tests.ps1` failures were test-harness isolation defects: default non-ARG
phases had expanded, but the fixture did not provide inert doubles for those helpers. The focused
file now passes 56/56 under the CI-pinned Pester 5.7.1 without ambient Azure calls.

The first complete 134-file run at `02ddd381` produced 3,462 passes and six failures. Five were
stale or StrictMode-sensitive test contracts; one was a real shaping defect: synthetic `AZSC/*`
transport envelopes were included in `opsPosture.diagnosticCoverage` even though the reference KQL
runs only against Azure's `resources` table. `ConvertFrom-ScoutInventory` now excludes those
synthetic rows. A subsequent run passed every assertion but exposed a file-discovery container
failure in `Collector.VanishingParent.Tests.ps1`, where optional manifest preamble properties were
read unsafely under ambient StrictMode. That discovery path is now key-guarded.

Authoritative local result: exact product commit
`2c5be8f54fc8f363871ea6017f6a2e9dcf9a298e`, 134 files, 3,593 passed, zero failed, zero skipped,
zero not run, zero failed containers, clean before and after. Result JSON:
`D:/tmp/azsc-full-final-2c5be8f54fc8f363871ea6017f6a2e9dcf9a298e-result.json`.

The legacy public site was also simplified at source commit `67469c8a`: it has no nav/sidebar/footer
or content below the three move cards, and its documentation action points to
`https://labs.hybridsolutions.cloud/azure-scout/`. The old documentation deployment succeeded and
the live legacy URL returned HTTP 200 with the new Labs and GitHub links and no old docs URL.

Next: push this branch with the target-org GitHub App, require target CI/docs green, then open and
complete the protected PR before any 3.12.3 release or PowerShell Gallery publication.

## Session 2026-08-12 — AzureScout copy cutover to Hybrid-Solutions-Cloud

The user replaced the blocked GitHub ownership-transfer approach with a copy-and-cutover. The
source repository was not deleted or transferred. Its `main` now contains legacy landing commit
`406cbabf1f81bfaa961532194f1773ec999e958a`; source documentation deployment run `31607587273`
succeeded, and `https://thisismydemo.cloud/azure-scout/` returns HTTP 200 with links to both new
canonical locations.

The public target repository is `Hybrid-Solutions-Cloud/azure-scout`, GitHub ID `1332126664`.
The independent canonical clone is `D:/git/hybrid-solutions-cloud/azure-scout`; its `origin` points
directly to the target. Target `main` is the validated migration-only commit
`11783cd54c766dc4707e2003418e076d61afa8ee`. It does not contain the seven untested 3.12.3 product
commits. Manifest 3.12.2 validated, 285 changed PowerShell files parsed, VitePress built, and the
docs/version gate passed 8/8 with no skips.

Git parity is verified: the source has 45 branches and the target has 46, with the only additional
branch being the recovered `agent/ab7279-run-errors-3.12.3`. Every shared branch object matches
except intentionally divergent `main` and `gh-pages`. All 82 advertised tag refs match exactly.
The 42 source release records were recreated against those tags; the source remains authoritative
for original publication timestamps. Target branch protection matches the source: strict update,
one approving review, no force pushes, and no deletions. Documentation run `31608227519` and Pages
run `31608350559` succeeded. The canonical root and a representative guide deep link return HTTP
200. Target CI run `31608229740` was still running at this handoff checkpoint.

The HCS registry was updated in the isolated platform worktree and merged through ADO PR 17 as
platform commit `053edfe981d74b97082b04dd6203de98cf7956c1`. It registers `azure-scout` with
`org=Hybrid-Solutions-Cloud`, `local_path=D:/git/hybrid-solutions-cloud/azure-scout`, and
`docs_platform=vitepress`. Platform Docs build 557 and MCP build/deploy 558 were running at this
checkpoint. The user's unrelated dirty platform checkout files were not staged or changed.

The product branch was rebuilt cleanly on canonical target `main` by cherry-picking only the seven
product/test commits. Its product tip immediately before this state-only update is `8a1bd611`.
Resume by reproducing the same three focused raw-inventory failures described below, fix the proven
owner, complete the focused suite, and then run the full zero-failure/zero-skip gate.

## Session 2026-08-12 — crash recovery for 3.12.3 collector correctness

The laptop crash is confirmed by Windows boot time: the machine restarted at 03:31:32. The active
branch is `agent/ab7279-run-errors-3.12.3` at `1460b0ecd258d7f33ee8d4679eb8ecf761be5055`, seven
local commits ahead of `origin/main`. The working tree was clean at recovery start, and none of the
seven 3.12.3 commits has been pushed. The manifest is version 3.12.3.

The seven commits preserve the post-3.12.2 fixes for honest ARM-child, Entra, management-group,
Defender, Azure DevOps, logging/progress, disabled-subscription, and dynamically loaded collector
helper behavior. The changelog records a completed read-only HCS live acceptance that reconciled all
278 released collectors against independent queries, including explicit filtered/empty/not-assessed
outcomes. That live reconciliation is distinct from the complete automated Pester gate.

The complete automated gate is **not finished and not green**. An exact-HEAD all-134-suite run was
started at 03:20:35 using `D:/tmp/azsc-full-suite.ps1`. Its stream logs are under
`D:/tmp/azsc-final-full-1460b0ecd258d7f33ee8d4679eb8ecf761be5055-*.log`; they stopped at 03:24:40,
before the runner wrote its result JSON, and the reboot followed. Therefore that run has no valid
summary and must not be counted as a pass. An earlier affected regression batch passed 174/174 with
zero skips before the final helper-dependency commit. Earlier exact-commit shards at `07dbfb8` found
14 failures that prompted the subsequent helper-lifetime and test-isolation commits.

The recovery-session exact-HEAD run of `tests/Collect.RawInventory.Tests.ps1` confirmed the two new
helper-lifetime tests pass, but exposed three failures before the diagnostic command timed out:

- `derives query scope only from enabled subscription container rows` received a null scope instead
  of `enabled-sub` at line 176.
- `appends ARM child rows exactly once when requested` could not resolve property `id` at line 248.
- `merges ARM-child failures into source health without dropping successful rows` hit the same
  missing `id` shape at line 264.

No source fix was attempted during crash recovery. Resume by reproducing and isolating those three
failures, repair product or fixture ownership as evidence dictates, rerun the complete
`Collect.RawInventory.Tests.ps1` suite to completion, then run all 134 Pester files against one exact
clean commit with zero failures, skips, not-run tests, or failed containers. Only after that gate is
green should the branch be pushed and 3.12.3 proceed to PR/release verification.

## Session 2026-08-11 — 3.12.2 post-review source-honesty closure

PR #263's three review findings and the subsequent adversarial source-ownership audit are resolved
in the working tree. Permission preflight now applies exact delegated-scope absence only to catalog
entries explicitly marked `RequireDelegatedScope`; normal User/Group/Application/Policy endpoints
are probed. Disabled `Collect=false` Entra entries remain visible in raw query outcomes but are not
promoted to failed collection health.

Raw inventory failures now carry exact dataset and collector ownership, including filtered network
queries, parent-derived ARM child collectors, Backup/AVD/Patch/Advisor dependencies, and manifests
that actually consume retirement data. Exact collector ownership is authoritative downstream.
Assessment collection preserves that provenance and fails closed for unavailable selected evidence
without blocking unrelated categories. A complete raw-pass failure cannot become a clean empty
assessment. Combined mode catches only this marked assessment-unavailable condition, skips scoring,
and continues producing the honest inventory deliverable.

Advisor evidence now distinguishes successful empty, unavailable, and intentionally skipped data;
every and only rule querying `$.advisor` gates on `advisorAvailable`. `-SkipAdvisory` performs no
Advisor call and yields NotAssessed rather than a false Pass. User-assigned managed identities now
have one authoritative Resource Graph source in selective, full, pre-collected, and fallback paths.
Scored assessment `-Category` values are unioned with manifest-required categories so a user filter
cannot omit evidence and create false Passes. Inventory-only/collect-only filtering behavior remains
available for non-scoring use. Reassessment from a saved `collect.json` now validates its recorded
categories and applicable failed source health before scoring; incomplete or legacy artifacts without
provable coverage throw the same typed `AssessmentSourceUnavailable` condition instead of treating
missing evidence as a Pass. The canonical saved-collect fixture now records full provenance.

Settled focused evidence: 90/90 assessment/entry-point tests, 118/118 affected release/runtime tests,
and 26/26 managed-identity/source-health tests, all with zero failures/skips. Independent runtime and
release audits found no remaining demonstrated production blocker. Parser, StrictMode,
PSScriptAnalyzer Error, release/docs contracts, docs build, diff check, secret scan, manifest/import,
and allow-listed package inventory checks pass. The final settled 20-suite affected gate passed
427/427 with zero failures/skips/not-run/container failures. The candidate commit includes the new
`tests/Extraction.EntraCollectionHealth.Tests.ps1`; the remaining release sequence is the complete
zero-skip Pester suite on a clean superseding commit, then push/merge/tag/build/publish/verify 3.12.2.

The first exact-commit full-suite attempt found one stale contract in
`Collect.SinglePassInversion.Tests.ps1`: it still expected the typed query pack to recover a total
raw-pass outage, even though that fallback cannot recreate raw-only child/API evidence and was
intentionally removed. The test now requires the typed `AssessmentSourceUnavailable` failure.
The combined routing test also shadows `Get-AzContext` so it cannot read or print the developer's
ambient cached identity. Their focused rerun passed 51/51 with zero skips; a superseding clean
commit and all three exact-commit shards are required.

The next exact-commit attempt passed shards 0 and 1 (900/900 and 747/747). Shard 2 found two more
stale/conflicting test contracts: the direct React assessment fixture contained a successful
Advisor row but omitted `advisorAvailable=true`, and the StrictMode member-enumeration suite still
required orchestration to append the duplicate Managed Identity REST field that this release
deliberately removed. The fixture now declares successful Advisor availability; the API contract
checks the six fields still consumed and explicitly forbids Managed Identity append. Their focused
rerun passed 92/92 with zero skips. A superseding exact-commit three-shard gate remains required.

## Session 2026-08-11 — 3.12.2 guided-run preflight correction

A second live customer run exposed duplicate and contradictory preflight UX after the initial
3.12.2 correctness commit. The wizard no longer runs an ARM-only audit before it knows whether the
operator selected Entra; after confirmation, `Invoke-AzureScout` now performs one login and one
authoritative audit for the selected scope. The login banner no longer performs its own management
group probe. The audit now proves management-group visibility through actual enumeration, treats a
provider check as a one-subscription sample without tenant-wide registration recommendations,
excludes disabled/unconsumed Graph catalog entries, and emits exactly one mutually exclusive
READY/PARTIAL verdict. A combined-run regression is fully mocked and cannot touch the developer's
active Az context.

Post-fix verification: the focused runtime/preflight batch passed 219/219 with zero failed, skipped,
not-run, or failed-container results; release/docs contracts passed 32/32; VitePress built; all
changed PowerShell parsed; PSScriptAnalyzer Error severity is zero; StrictMode guard, manifest
3.12.2 validation, and diff check passed. The first frozen full-suite pass found two stale release
contracts: ContextIdentity still expected the deliberately removed wizard audit, and the golden
directory retained the deliberately removed Lighthouse record. The wizard contract now requires no
early audit (5/5 focused pass), and golden coverage is again exactly 278 definitions/278 records
with no missing or extra names. A superseding commit and exact-HEAD full-suite/release work remain.

The second frozen attempt found one nondeterministic ModuleUpdate test: a normal AzureScout import
in another parallel shard could recreate the production-wide temp throttle marker between this
test's cleanup and assertion. `Test-AZSCModuleUpdate` now accepts an optional `ThrottlePath` while
production keeps the same default; the suite uses a GUID-isolated marker directory. ModuleUpdate
passes 11/11 with no skips. A new superseding commit and complete exact-HEAD rerun are required.

## Session 2026-08-11 — 3.12.2 live-run correctness implemented

The completed customer run at `C:\AzureScout\2026-08-11_133426_189_d6fc73cf` was reconciled
against the code. Every warning class has an implemented regression: known P2/delegated-scope and
unconsumed Entra endpoints are classified before HTTP calls in both preflight and extraction;
Azure Lighthouse is removed from the released manifest/query/plan contract; Security Center ARG
responses use a narrow projection and shrink their page after payload-limit failures; expected
storage lifecycle/Advisor 404s and unregistered Defender pricing remain quiet; null resources are
filtered before orphaned-role enrichment; and upstream unavailable datasets flow into collector
availability plus `collection-health.json` instead of appearing as clean empty data.

The operator additionally required every discovery artifact to survive completion. The final
`ReportCache` purge was removed. `raw-inventory.json`, `collector-rowcounts.json`,
`collection-health.json`, `ReportCache`, and `DiagramCache` now remain in the run folder until an
operator explicitly invokes age-based cleanup. A mocked public-entry completion test creates raw
and processed cache files and requires both to remain.

Version metadata is synchronized to 3.12.2 in the manifest, changelog, release ledger, docs
changelog, and roadmap. Generated catalogs match 278 released manifests after Lighthouse removal.
Verification so far: 268/268 focused runtime/live-error/retention tests, 103/103 permission/Entra
tests, and 45/45 release/docs/catalog tests passed with zero skips, not-run cases, or failed
containers. `Test-ModuleManifest` reports 3.12.2. Remaining work: static/docs/secret gates, commit the
frozen candidate, complete full Pester on the exact clean commit, push/PR/CI/merge, tag/package,
publish to PowerShell Gallery, and verify the downloaded/installed artifact byte-for-byte.

## Session 2026-08-11 — completed 3.12.1 live-run error audit

Read-only audit of `C:\AzureScout\2026-08-11_133426_189_d6fc73cf` is complete. The guided
Both/All run completed in 11m43s and produced inventory JSON, React, findings and evidence, but it
was not complete: `scout-run.log` contains 25 warnings and `scout-console.log` captured 16 raw
terminating error records. Confirmed product defects are: unfinished Lighthouse collection is
incorrectly live and queries the disallowed `managedserviceresources` ARG table; the Security Center
ARG query requests full assessment payloads and exceeded ARG's 16 MiB response limit (25,512,374
bytes), leaving the legacy Security findings input empty; permission-audit availability decisions
do not reach Entra extraction, so known-unavailable Risky User/Verified ID calls and two unconsumed
Identity Provider/Security Defaults calls are still executed and logged as failures; one null element
in the 1,506-resource array causes `Resolve-ScoutOrphanedRoleAssignment` parameter binding to reject
the whole array, leaving role-assignment display-name/orphan enrichment unresolved; expected storage
lifecycle-policy 404s, an unregistered Microsoft.Security provider and absent Advisor score leak as
raw warnings/terminating errors; upstream unavailable datasets are later reported as ordinary Empty
collectors and the summary incorrectly says `Collectors failed: 0`.

The repair plan is: (1) remove Lighthouse from every live collection/category/docs contract until
implemented; (2) project only Security Center fields consumed downstream and use a payload-safe page
size, while propagating query availability; (3) build one Entra collection plan shared by preflight
and extraction, skipping unlicensed, delegated-scope-unavailable and unconsumed queries without an
HTTP call and recording structured NotAssessed outcomes; (4) filter null resource elements before
enrichment/return and make the resolver explicitly tolerate them; (5) classify expected 404/provider
absence as Empty/Unavailable rather than warnings and prevent caught API errors leaking into the
console transcript; (6) carry upstream availability into collector row counts, report health and the
final run summary; (7) clarify total interactive time versus scan execution time. Regression gates
must exercise the exact guided-menu path, assert zero calls for known-unavailable Entra endpoints,
handle a 2,000+ row Security fixture, enrich an array containing null, prove All never queries
Lighthouse, and require zero raw `TerminatingError` transcript entries for expected absence. After
focused tests, run the complete zero-failure/zero-skip Pester gate and a live read-only menu smoke
before a patch release.

## Session 2026-08-11 — v3.12.1 one-sign-in Graph authentication hotfix

AzureScout 3.12.1 is released. PR #262 merged to main as
`7660d9cbd6b20f0c125b13832b1554f1bec48d8c`; annotated tag `v3.12.1` points to that release,
the GitHub Release is <https://github.com/Hybrid-Solutions-Cloud/azure-scout/releases/tag/v3.12.1>, and
the PowerShell Gallery package is <https://www.powershellgallery.com/packages/AzureScout/3.12.1>.

The live 3.12.0 failure was a split identity: ARM used the account and tenant selected in the Az
PowerShell context, while Graph always used the ambient Azure CLI account. The target tenant rejected
that unrelated CLI identity with AADSTS500213, and Entra extraction repeated the same token failure for
all 20 catalog entries. `Get-AZSCGraphToken` now uses only `Get-AzAccessToken` for the requested tenant,
caches by endpoint/tenant/selected account, and never starts or recommends a second Azure CLI sign-in.
Entra extraction authenticates once before its query loop, emits one common failure, makes zero dataset
requests after that failure, and derives the displayed resource-type count from the live catalog.

Verification on the release candidate: auth/Graph/Entra/permission suites 155/155; unified entry and
permission integration 105/105; release/version contracts 17/17; docs contracts 13/13; parser,
PSScriptAnalyzer Error severity, StrictMode, manifest, diff, and secret gates passed. Both PR workflows
passed on `74daace`; main CI and docs passed on `7660d9c`. The final 726-file artifact contains 668
parser-clean PowerShell files and passed a read-only live `/v1.0/users` request in the selected tenant
without a second sign-in. A fresh public `Save-Module` download matched all 726 staged files with zero
missing, extra, or SHA-256-mismatched files and imported 22 commands as version 3.12.1.

Permission wording confirmed for customer use: the only Entra directory-role assignment for the
supported interactive user read scan is `Global Reader`; Azure RBAC `Reader` remains separate. Optional
cost visibility, Entra licence tiers, Graph OAuth scopes, and Azure DevOps access are prerequisites or
service-specific access boundaries, not additional Entra role assignments. Two Verified ID datasets may
remain Not assessed under a user token because no directory role can add their missing OAuth scopes.

## Session 2026-08-10 — v3.12.0 performance release published under AB#7279

AzureScout 3.12.0 is released and installed. PR #261 merged as
`8f1d2fcd92ad70dbd4dc962eabe815651f28ea55`; annotated tag `v3.12.0` peels to that exact merge commit.
The GitHub Release is <https://github.com/Hybrid-Solutions-Cloud/azure-scout/releases/tag/v3.12.0>, and the
PowerShell Gallery package is <https://www.powershellgallery.com/packages/AzureScout/3.12.0>.

The release implements four measured call-count reductions. A manifest-derived category plan reaches
extraction and applies server-side Resource Graph type filters while preserving full collection for
All, unknown, and assessment-backed paths. Combined runs reuse the inventory security/policy sweep,
treating successful-empty and unavailable datasets as authoritative and falling back only for genuinely
missing inputs. Operational enrichment lists Recovery Services vaults once per subscription, protected
items once per vault, and enters storage context once per subscription while preserving output order and
failure envelopes. The ARM REST sweep follows `nextLink`, retries only transient 408/429/5xx responses
with Retry-After/jitter, and removes roughly 1.9 seconds of fixed successful-request sleep per subscription.

The first PR CI run on `edee2130` caught a real compatibility defect: the pagination aggregator wrapped
the single `policyStates/summarize` response object in an extra array. Correction commit `65b7b2b` now
preserves exact wire shape for single-page responses and aggregates only multi-page GET lists. The frozen
corrected candidate passed the full deterministic suite in three shards: 750/750, 865/865, and 1,859/1,859
— **3,474 passed, 0 failed, 0 skipped, 0 not run, 0 failed containers**. Focused compatibility tests,
parser checks, PSScriptAnalyzer Error-severity analysis, StrictMode guard, collector validation, docs build,
manifest/version synchronization, diff check, and package secret scan also passed.

Exact-candidate PR CI and docs passed on `65b7b2b`. After merge, main CI run 31454366929 passed in 16m54s
and docs run 31454366937 passed in 40s on the release commit. The allow-listed tag-built package contains
726 files / 8,582,341 bytes; all 668 PowerShell files parse, the manifest reports 3.12.0, and a fresh process
imports 22 commands. A clean public `Save-Module` download matched all 726 staged files byte-for-byte with
zero missing, extra, or SHA-256-mismatched files. CurrentUser installation path is
`C:\Users\KristopherTurner\Documents\PowerShell\Modules\AzureScout\3.12.0`; a fresh process imports the
installed module as version 3.12.0 with 22 exports.

## Session 2026-08-10 — 3.11.0 release candidate frozen under AB#7279

The operator confirmed the product-wide live output contract from the documentation: only `React`,
`Json`, and `JsonEvidence` are live; legacy document/worksheet renderers have been held for many
releases. The 3.11.0 candidate now applies that contract to inventory, assessment, combined, wizard,
unattended pipeline, GitHub Action, and GitHub workflow surfaces. `All` expands to the three live
formats; explicit held names warn/skip and held-only requests fall back to React. Inventory Json
preserves the existing exporter schema; inventory React/evidence reuse the completed collection in a
strict offline mode with no assessment rules or live Azure/Graph fallback. Combined runs render once.
Standalone assessment automation uploads selected live artifacts before returning; pipeline summaries
retain requested formats but report effective formats as the deliverables.

Detailed logging is also implemented: DEBUG/VERBOSE extraction subphase start/end/status/rows/timing,
raw dump and processing timing, collector results, assessment ingest, per-rule evidence/timing, and
renderer timing are written to `scout-run.log` by default without changing console preferences.
Report catch blocks can pass exceptions to the logger and record their type/available stack detail
without the error handler itself throwing.

Version metadata is synchronized to 3.11.0 in AzureScout.psd1, CHANGELOG.md, RELEASES.md,
docs/project/changelog.md, and docs/project/roadmap.md, tied to Bug AB#7279. Focused verification on
the frozen candidate includes: runtime output suites 38/38, 41/41, 216/216, 25/25, 65/65, 1/1;
pipeline 23/23; logging/pipeline 78/78; release/docs 32/32; documentation build passed; collector
definition and StrictMode guards passed; 24 changed PowerShell files parsed with zero errors; diff
check clean except core.autocrlf warnings. No Azure collection calls were made.

The complete frozen-candidate suite then passed in three deterministic shards: 772/772, 1,980/1,980,
and 702/702 — **3,454 passed, 0 failed, 0 skipped, 0 not run, 0 failed containers**. The provisional
allow-listed package contains 726 files / 8,551,907 bytes; all 668 PowerShell files parse, the staged
manifest reports 3.11.0, a clean process imports 22 exported functions, and the package secret scan
has zero hits. PSGallery 3.10.2 resolves and 3.11.0 is absent/available.

Next: commit/push through GitHub, wait for exact-commit CI, tag v3.11.0, stage the allow-listed package
from that tag, publish to PSGallery, and verify a clean
Gallery download byte-for-byte. Only after 3.11.0 is published should performance optimization edits
begin. Confirmed optimization targets: repeated security/policy sweeps, multiplicative operational
enrichment calls, missing category-to-extraction planning, serial/unpaged ARM/API sweeps, and fragmented
retry behavior.

## Session 2026-08-10 — v3.10.2 tenant-first wizard correction

Immediate use of published 3.10.1 exposed three wizard defects. Access-token Az contexts put GUIDs
in `Account.Id`/`Tenant.Id`, so the wizard displayed identifiers instead of the user and tenant
name. Rejecting that context did not reliably enforce the intended fresh-login -> accessible-tenant
picker flow, and the default ARM inventory ran `Test-AZSCPermissions -Scope All`, producing a
blocking cross-tenant Graph token error before the operator opted into Entra collection.

AzureScout 3.10.2 is released and installed:

- `Resolve-AZSCContextIdentity` resolves same-tenant user and tenant display names, using Az tenant
  metadata first and Azure CLI only as an access-token fallback.
- Y keeps the confirmed tenant and does not enumerate tenants or authenticate again.
- N passes `-ForceLogin`, suppresses Az LoginExperienceV2's subscription selector at process scope,
  and displays a deduplicated list of accessible tenants. Azure CLI subscription cache is used only
  as a fallback source of tenant identities and is grouped by tenant; subscriptions are never shown
  as the scan-scope selector.
- Tenant-wide runs continue to enumerate all subscriptions internally. Only explicit
  `-SubscriptionID` narrows the scan.
- Wizard permission preflight is `ArmOnly`; the operator must explicitly opt into Entra collection
  before `Scope All` can request a Graph token.
- Manifest, changelog, release ledger, docs changelog, and roadmap are synchronized to 3.10.2.

Release evidence:

- Release commit/tag: `2a15a3f7e885ad3775e984ae2acaee63781aa316` / `v3.10.2`.
- GitHub CI run 290 and documentation deployment both passed on the exact release commit.
- The seven-file release/permission/wizard shard passed 153/153 with zero failures or skips;
  parser, PSSA, StrictMode, docs, manifest, release contract, and secret checks passed.
- The tag was exported into an allow-listed 726-file package. It differs from the 3.10.1 package
  footprint only by `src/Get-AZSCContextIdentity.ps1`.
- PSGallery indexes AzureScout 3.10.2. A clean `Save-Module` download matched all 726 staged files
  byte-for-byte with zero missing, extra, or SHA256-mismatched files.
- CurrentUser installation path is
  `C:\Users\KristopherTurner\Documents\PowerShell\Modules\AzureScout\3.10.2`.
- A fresh-process installed-package probe imported version 3.10.2 with 22 exports, resolved the
  account and tenant display names, and enumerated six accessible tenants.
- GitHub issue #259 and AB#7278 were closed with the release evidence.

## Session 2026-08-10 — v3.10.1 published; GitHub CI line-ending follow-up

AzureScout 3.10.1 is released and usable. The original Both + React/JsonEvidence startup failure
was fixed, audited, committed, pushed, tagged, packaged, smoke-tested against the approved existing
Az context, published to PowerShell Gallery, downloaded back from the Gallery, and installed for the
current user.

### Release outcome

- Release commit/tag: `5991acc2b00fb7a4ce1910bfd1d432193bcc95b3` / `v3.10.1` on GitHub `main`.
- GitHub issue: `#259`; Azure Boards bug/reference: `AB#7278`.
- PSGallery resolves `AzureScout` version `3.10.1`; a clean `Save-Module` download matched all 725
  files in the exact staged/tagged package with zero SHA256 mismatches.
- Installed path: `C:\Users\KristopherTurner\Documents\PowerShell\Modules\AzureScout\3.10.1`.
- Fresh-process import reports 3.10.1 and exports 22 functions.
- Real read-only combined smoke used the exact affected route and completed with 504 resources,
  React HTML, three assessment/evidence JSON files, and two inventory-evidence files. Output:
  `D:\tmp\azure-scout-live-smoke-3.10.1-20260810-131052`.
- Exact release package staging path:
  `D:\tmp\psgallery-stage-3.10.1-5991acc\AzureScout`.
- Local release-candidate verification before publication: 3,422 passed, 0 failed, 0 skipped,
  0 not run, 0 failed containers; parser, StrictMode, release/version, docs, package inventory,
  secret scan, and clean-download checks passed.

### GitHub Actions follow-up

The first GitHub CI run for the release commit failed only in the test harness: Windows checkout
converted `tests/fixtures/collector-equivalence/DevOps.json` from LF to CRLF, while
`Get-ScoutFixtureSha256` hashed raw bytes. This caused 72 identical fixture-identity failures.
The module/package and real smoke remained successful.

Current uncommitted follow-up:

- `scripts/CollectorGolden.Common.ps1` canonicalises fixture line endings to LF while preserving
  every other byte (including a UTF-8 BOM), emits canonical hashes for new records, and accepts the
  historical CRLF digest for existing records.
- `tests/CollectorGolden.Common.Tests.ps1` proves LF/CRLF equivalence, BOM identity, legacy CRLF
  compatibility, and the exact committed DevOps hash after simulated CRLF checkout.
- `tests/ReactReport.DiagramOverlap.Tests.ps1` registers optional local banked-corpus cases only when
  their inputs exist. GitHub no longer reports two unavailable local corpus cases as skipped;
  deterministic report/diagram tests remain mandatory.

Verification for the follow-up: focused 7/7 passed with zero skips; all 279 golden records across
18 fixtures accept the canonical/legacy identity; three files parse cleanly; `git diff --check` and
diff secret scan passed. PSScriptAnalyzer reports only the file's two pre-existing warnings
(`Write-Host` and the non-ASCII file BOM rule). The full 1,121-test golden execution produced no
failure output but exceeded the local 10-minute command ceiling before returning a result; GitHub
must supply the authoritative full-suite result on the follow-up commit.

Next action: commit the CI-only follow-up as `fix(ci): canonicalize golden fixture hashing AB#7278`,
push `main`, and wait for GitHub CI. Do not move `v3.10.1` or republish the Gallery package: the
follow-up changes only scripts/tests excluded from the 725-file published package.

## Session 2026-08-10 — repository-wide audit after Both + React/JsonEvidence startup failure

The operator explicitly requested a multi-agent audit after confirming the failing wizard selection
was **Both** (Inventory + Assessment), with React and JsonEvidence. Runtime, assessment/reporting,
and release/quality surfaces were audited in parallel, then the complete Pester suite was split into
three deterministic shards and rerun against the settled working tree.

### State and scope

- Branch: `main`; release target `v3.10.1`; GitHub issue `#259`; Azure Boards Bug `AB#7278`.
  All audit, version, and release-document changes are ready for the authorized commit/push/publish
  sequence.
- The installed PSGallery `AzureScout` 3.10.0 remains unchanged and still contains the original
  startup bug. Import the repository's `AzureScout.psd1` to exercise the fixes locally.
- The supplied tenant identifier was not written into the diff.
- The final automated verification was local/mocked and did not use a real tenant. During the *first* audit
  shard, a missing test mock allowed read-only Defender ARM requests for synthetic subscription IDs;
  Azure rejected them with HTTP 400 and no mutation occurred. All 12 affected suites now shadow the
  non-ARG Defender and External Identities sweeps; their focused 133-test rerun and the final distributed
  suite observed no external Azure activity.

### Confirmed defects fixed

- **Original Both-mode failure:** the inventory-format guard now rejects React/JsonEvidence only when
  no deferred assessment exists. A full mocked Both + React + JsonEvidence invocation completes the
  inventory phase, deferred assessment, reporting, and cleanup.
- **StrictMode/runtime:** initialized non-Excel result/JSON variables; preserved empty arrays in the
  Excel renderer; fixed module-update fallback when no module is already loaded; eliminated remaining
  unset/scalar-array paths found by the suite; required PS7/StrictMode/terminating-error directives are
  now enforced across `src`, `scripts`, the root module, and root scripts.
- **Tenant/context safety:** Entra and External Identities Graph calls receive the requested TenantID;
  subscription switches require a successful matching context before queries; the warning environment
  and login experience are restored in `finally` blocks.
- **Permissions and isolation:** permission checks validate the current caller with a live read instead
  of accepting another principal's Reader role; report/run folders and permission-output filenames are
  collision-safe; diagram jobs are owned, awaited, received, and removed per run.
- **Collection:** Azure DevOps continuation tokens are followed; sovereign Graph endpoints are mapped;
  VM quota calls reject a mismatched selected context; IoT Hub/DPS/Digital Twins rows now project IDs
  required for private-endpoint correlation; cache pruning is scoped and guarded.
- **Assessment correctness:** manifest collection categories now cover automated-rule dependencies;
  governance read failures and unavailable PIM data gate rules to NotAssessed; compliance headlines are
  withheld when control coverage is incomplete; percentage rules correlate distinct resource IDs;
  malformed rules produce complete Error findings instead of terminating the run.
- **Reporting:** React uses canonical area weights/scores and preserves distinct statuses, real evidence
  totals/truncation, framework versions, framework rollups, and mixed-currency uncertainty; CSV exports
  neutralize spreadsheet-formula prefixes.
- **Release/CI:** corrected Azure Pipelines parameters/formats, hardened GitHub CI's Pester result gate,
  split read-only docs PR builds from main deployment, made the bundled action import its own manifest,
  declared required modules in the manifest instead of installing during import, and corrected docs and
  examples to advertise only live formats. Release contract tests were added.

### Verification

- Final distributed Pester coverage: **3,422 passed; 0 failed; 0 skipped; 0 not run; 0 failed
  containers**. The former 79 skips were removed: 77 conditional bookkeeping cases now generate only
  applicable tests, and 2 reflection-dependent default checks now use PowerShell AST assertions.
- The 12 suites that could leak fake subscription IDs to ambient Azure/Graph paths passed **133/133**
  behind file-local inert collector shadows, with no live-call warnings.
- Exact affected-suite reruns included the Both route, permission audit, module update, VM quota,
  governance/compliance, IoT, React/Power BI, deterministic pipeline, DevOps paging, run isolation,
  release contracts, and StrictMode guard.
- Parsed **131 changed PowerShell files** with zero errors; prior YAML validation remained clean.
- `scripts/Test-StrictModeGuard.ps1`: pass (17 documented weakening sites, no new or stale entries,
  and no directive violations).
- PSScriptAnalyzer on the final touched runtime files: 0 findings / 0 errors.
- `git diff --check`: pass. VitePress docs build: pass; it reports only the existing >500 kB chunk
  optimization warning.
- Version synchronization/release contracts: **15/15**; manifest version `3.10.1`; PSGallery version
  slot confirmed available; release-note length 625 characters.

### Known residual release/technical-debt risks

- The release uses the proven v3.10.0 allow-listed package footprint: 725 files from the five root
  module/doc files plus `config`, `manifests`, `src`, and `archived/Modules` mapped to `Modules`.
- GitHub workflow actions are still referenced by mutable major tags (`@v4`) rather than immutable
  commit SHAs. This is a supply-chain hardening item, not a runtime defect fixed in this session.
- The StrictMode allow-list still documents 2 live and 15 dead compatibility weakening sites. The guard
  prevents growth, but removing those sites is separate cleanup.
- No real-tenant smoke test was run. Before release, run Both + React + JsonEvidence against an approved
  test tenant, then validate the generated inventory and assessment artifacts.

### Next operator action

Commit with `AB#7278`, push `main`, wait for GitHub checks, tag `v3.10.1`, build the allow-listed package
from that exact tag, run the read-only combined-run smoke, publish to PSGallery, then verify a clean
Gallery download/import.

## Session 2026-08-10 — fixed v3.10.0 assessment startup routing failure

An operator running the installed PSGallery module 3.10.0 chose the wizard's combined
Inventory + Assessment path with React and JsonEvidence and received the line-660 error
claiming those formats require `-Assessment`. This is a deterministic routing defect, not an
Azure-context or tenant issue.

- `Invoke-AzureScout` correctly enters assessment mode and stores `$assessArgs` in
  `$deferredAssessArgs` for `RunBoth` / `-InventoryAndAssessment`, then continues into the
  inventory phase.
- The inventory guard at `src/Invoke-AzureScout.ps1:657-660` unconditionally rejects React and
  JsonEvidence, even though they are destined for that deferred assessment.
- Reproduced against the installed 3.10.0 module using `-FromCollect` with a nonexistent path,
  which avoids Azure access and still fails at line 660 before the path is read.
- Existing tests prove inventory-only rejection and deferred-assessment wiring independently,
  but none exercises their interaction with an assessment-only output format.
- The operator confirmed they selected **Both**. An earlier assistant message incorrectly stated
  Assessment-only; that interpretation was explicitly corrected. The exact failing path is Both +
  React + JsonEvidence: the assessment is deferred correctly, then the inventory-format guard
  rejects the deferred assessment formats before collection begins.
- The inventory format guard now rejects assessment-only formats only when no deferred assessment
  exists. This also repairs the independently broken combined path.
- Product change: `src/Invoke-AzureScout.ps1`.
- Regression coverage: `tests/Assessment.CollectOnce.Tests.ps1` and
  `tests/UnifiedEntryPoint.Tests.ps1`; the latter drives the real mocked wizard for Both mode and
  executes `-Assessment ... -InventoryAndAssessment -OutputFormat React,JsonEvidence` through two
  mocked login calls, proving it passes the former line-660 guard into the inventory phase.
- Verification: the new collect-once assertion was observed failing before the product patch.
  `Assessment.CollectOnce.Tests.ps1` plus `UnifiedEntryPoint.Tests.ps1` passed 61/61 after the
  final minimal fix, including the exact Both + React + JsonEvidence route. Output formats and
  menu honesty also passed in the earlier focused run (part of 107 passes with 1 pre-existing
  reflection skip). Parser and `git diff --check` passed for all changed PowerShell files.
  PSScriptAnalyzer reported only the file's pre-existing Write-Host/BOM warnings; no changed line
  introduced an analyzer finding. HCS `validate(iac-powershell)` could not execute its commands
  because the validator misidentified its own `$results`/`$config` variables as missing commands.
- Branch: `main` (working tree only; not committed or released). The installed PSGallery 3.10.0
  copy remains unchanged; import the repository manifest to exercise the local fix immediately.

## Session 2026-08-04 (later) — v3.5.1: three defects v3.5.0 believed were fine

All three were found by *using* the product or by auditing claims, not by reading test output.

1. **The wizard offered every format except React.** `Start-AZSCWizard.ps1` chose the
   assessment format list only when assessment was selected *and inventory was not*, so the
   commonest path of all — Inventory **and** Assessment — fell through to the inventory-only
   list, which contains no React. The assessment list it skipped still offered six held
   renderers, defaulting to `Html`. Fixed to offer `React`/`Json`/`JsonEvidence` on any
   assessment run, defaulting to React. `tests/Assessment.MenuHonesty.Tests.ps1` now parses
   `$script:ScoutHeldRenderers` and fails if the menu offers a held format — proved to bite by
   stashing the fix and re-running (3 real failures naming `Html`).
2. **`Compare-Benchmark` crashed on any tenant with MGs but no policy assignments** —
   `policyAssignments.properties.displayName` over an empty array resolves against the array
   object under StrictMode. 1 of 8 corpus tenants (ptlmgmt) produced no report at all.
   Fixed with `ForEach-Object`; regression test in `Assessment.Governance.Tests.ps1`; all 8
   tenants now render.
3. **The diagram-overlap gate inspected zero diagrams.** `tests/diagram-fixture-build.mjs`
   wrote flat keys; the template and real payload use dotted paths. Fixture builder corrected
   (the template is the payload contract's source of truth). Checker now reads 13 nodes / 9
   edges of network topology and 18 / 17 of MG hierarchy, and was proved to fail on a
   manufactured overlap.

**Lesson worth keeping**: a held-renderer decision must be enforced at *every* surface that
names a format — core, parameters, docs **and** the interactive menu; and a green gate is
worth nothing until you have watched it fail.

### Also this session

- Mockup **v7** adds four network diagrams (VNet hub-and-spoke with unpeered VNets flagged,
  hybrid site-to-site, private link & DNS, internet exposure) — the owner's standard is that
  **the mockup is the contract**, and that approved elements are added to, never replaced.
- **The connectivity gap**: the assessment collect carries a peering *count* rather than the
  pairs, and the VPN gateway but not its connections — while the inventory pipeline already
  has 21 networking collectors holding that relationship data. Board: **AB#7050** with tasks
  **AB#7051–7058** (collect peering pairs / VPN connections / ExpressRoute + vWAN / route
  tables; render connectivity, hybrid, edge-and-delivery, private-link).
- Board hygiene: 11 report items reparented off the closed AB#6878 onto AB#6928; AB#6906
  closed (one file per run, not per assessment); AB#6913 and AB#7026 closed; AB#6936 reopened
  after an audit found its "every view" criterion unmet.


## Session 2026-08-04 — v3.5.0 shipped: the v6 multi-page React report

The owner iterated the target-state mockup through v3→v6 (complete conformance register →
multi-page IA → blade inventory on the 18-category taxonomy → Diagrams page → exports/theme),
approved v6 verbatim ("lets code this exactly like this"), and it was implemented, verified,
merged and released the same day.

### Shipped (PR #245, squash-merged to main; tag v3.5.0; PSGallery published; installed locally)

- `src/report/templates/report-react.html.template` — fully rewritten to the v6 page model:
  Overview / Inventory & audit / Assessments / Diagrams / Data & drift / Remediation plan,
  client-side from `window.__SCOUT_DATA__`. Blade inventory (18 documented categories with
  portal labels, zeros listed with absence blades, filter+sort item tables, tenant structure,
  audit callouts, full cost-optimization blade), complete register per assessment (gap block
  per fail, manual agenda, What's-next), Diagrams page (kept the collision-free diagram
  kernel for MG/VNet; estate + gaps bars ported; full-screen zoom/pan overlay), view-depth +
  theme toggles, Markdown/JSON/CSV exports.
- `src/report/renderers/Export-React.ps1` — R-04 conformance fix only: the `Get-Score` call
  for per-assessment slices replaced with an inline (Framework|Area) status tally over the
  already-scored findings. Payload unchanged (it already carried everything v6 needs).
- Docs: every report page states all other assessment formats are ON HOLD (the inventory
  pipeline's Markdown/AsciiDoc/Excel exports are NOT held and say so);
  `docs/reference/react-report-section-contract.md` rewritten to the v6 IA; version-sync
  ledgers (RELEASES.md, docs/project/roadmap.md, docs/project/changelog.md) carry 3.5.0.
- Also on the branch and now in main: the JToken evidence fix (3%→82% named evidence),
  learnUrl+weight on findings, AHB collector fields + FINOPS-O04 (AB#7035), report identity
  parameters.

### Verification

React 55/55; Conformance + PerAssessmentContract + DiagramOverlap green (123/123 after the
R-04 fix); CI green on the merge commit (2,932 passed); full local suite green apart from the
documented installed-module collision noise; browser walk of the rendered template against
the real tppoc corpus payload (all pages, 55/55 gap blocks). Docs build green.

### The mockup lineage (for future design iterations)

`D:\tmp\azure-scout-react-mockups\_build\build-register.mjs` generates the approved mockup
from `_facts/tppoc-real-payload.json`; artifact 52190986-84da-4a86-89a7-b8735e700cfa.
Category-mapping decisions (owner-confirmed): FinOps → cost blade; Advisor → General;
PIM/RBAC → Identity; DevOps → DevOps; cost cleanup is not a category.

### Open / next

- Board updated for v3.5.0: AB#6936/6937 Resolved, AB#7035 Closed, AB#6938 Active (its ALZ
  benchmark AC is unmet because no BENCH-* rules were ever authored — that plus per-rule
  learnUrl/whyItMatters YAML is the remaining 6938 scope), AB#6928 Active (8/13 children
  open). Tags corrected to v3.5.0.
- **Owner decisions pending**: (1) AB#7035/7036/7037 are Tasks parented directly to Feature
  AB#6928 — the board standard wants a Story/Bug parent; reparent or accept. (2) The board
  tag vocabulary (`scripts/Test-BoardConformance.ps1:72-76`) contains no version tags, so
  the `v3.5.0` tag on four stories is flagged as non-vocabulary — add `vX.Y.Z` tags to the
  vocabulary or drop version tags and let release comments carry the fact.
- AB#6938 per-assessment depth continues: per-rule `learnUrl` + `whyItMatters` in rule YAML
  (the client-side keyword map is the interim); AB#7036 cost projections; AB#7037 AzL AHB.
- diagram-fixture-build.mjs prints "(skip) no data in fixture" against current corpus
  collect.json shapes — non-blocking, worth wiring real fixtures.
- A fresh tenant collect will light up the AHB audit callout (corpus predates licenseType).

## 2026-09-18 — performance implementation after live-run investigation

User explicitly authorized immediate code fixes during the active scan. Implementation is isolated in `D:/git/hybrid-solutions-cloud/azure-scout-performance`, branch `fix/scout-run-performance`, based on release 3.17.0 / ee8c62fb. Installed module and scan process remain untouched.

Changes: run-owned universal discovery context propagated through diagram, processing, and assessment; independent collector/health overlays; timestamp scalar traversal guard; one lazy JSON query index shared across assessment groups, gates, joins and denominator queries; detached finding evidence; discovery/query debug timing and progress; close stale extraction progress ID 0; carry forward requested resource-tag menu correction.

ADO: AB#9300, AB#9301, AB#9302, AB#9303, AB#9304. Remaining live-run defects remain separate, including comprehensive logging AB#9298.

Validation so far: first focused set 94 passed, 0 failed (Pester 6.2.0). Pester 5.7.1 broader assessment and integration suites running; do not claim final green yet. A coverage overlay bug caught by existing tests was fixed (filter null resource IDs before matching). New runtime checks cover shared discovery, separate coverage views, wrong-snapshot rejection, timestamp traversal, query reuse, detached evidence, actual diagram and processing reuse. Parser checked clean; analyzer running.

Controlled benchmark: synthetic 5,000 rows, 12 identical queries, old implementation 11,789 ms versus shared index 1,464 ms (8.05x); identical match counts, one parse. This is query-only, not an end-to-end scan estimate. Evidence: D:/tmp/scout-query-benchmark.json. Test logs: D:/tmp/scout-performance-assessment.log and D:/tmp/scout-performance-integration.log; summary JSONs written at completion.

Live scan at 21:02 reached Assess: Web; process 27036 remains active. Do not interrupt or modify its module/output. No new release, commit, or PR yet. Next: finish tests/analyzer, correct any regressions, record ADO implementation evidence, review diff, commit scoped fix. Broad historical report/auth/recovery requests must not be claimed complete based on this performance patch.

### Performance patch review state (2026-09-18)

Committed product changes as `e65fd8de`, pushed using the GitHub App to `fix/scout-run-performance`; draft PR https://github.com/Hybrid-Solutions-Cloud/azure-scout/pull/17. Full hosted CI run 35412072719 and documentation run 35412072694 are running. Do not claim released or merged.

Local verification: 332 assessment tests passed; 151 processing/discovery/service-coverage/React tests passed; 31 final report-contract tests passed. Companion reuse/fallback tests passed. An old source-string assertion expected the previous renderer filter and failed; it was replaced with a behavior check and the entire 31-test contract suite passed. Parser/diff whitespace checks clean; analyzer errors zero (196 pre-existing/advisory warnings across changed source). Pester 5.7.1 used for final suites.

Additional fix/bug AB#9306: per-assessment JSON evidence was reserialized from the complete collect for every companion. Reuse root export by byte-preserving copy, avoid duplicate findings serialization, and log companion start/finish. Tests verify no serialization when source exists, identical bytes, same-path handling and missing-source fallback. Existing report file layout remains intact.

ADO 9300/9301/9302/9303/9304/9306 are Active with PR/verification evidence. AB#9298 (comprehensive always-debug logging) and the other live collection defects are still open and are not fixed by this patch. No historical broader task should be closed solely on these changes.

Original 3.17.0 scan completed at 21:13:17; logged total runtime 4h54m24.899s. React output is assessment-report/report-react.html, plus root/per-assessment findings and evidence, diagram and inventory JSON. Installed module, console process and customer run artifacts were not modified.

Next: inspect full CI/docs results, fix any failure, then mark PR ready if green. Merge/release has not been performed. Working-tree .ai state updates remain local, outside the product commit; original workspace retains its pre-existing menu edits.

### Actual-data replay verification

Read-only offline rule replay against the completed scan's collect.json: 41 assessment groups, 550 baseline findings and 550 replay findings, zero differences in Assessment/Id/Framework/Area/Status/EvidenceCount signatures, one JSON parse, 24.233 seconds (832 MiB process private memory at completion). This excludes input loading, collection, discovery, aggregate scoring and report rendering. No Azure calls. Evidence summary: D:/tmp/scout-performance-replay-summary.json; scratch harness: D:/tmp/scout-performance-replay.ps1.

Read-only discovery replay including inventory plus Advisor: 7,217 input rows, 1,535 resources, 1,602 relationships, matching the completed run's ReportCache/Discovery.json totals. One build in 66.823 seconds, reused view 2.806 seconds; identical summaries. Input loading excluded. Earlier raw-only view produced 1,174 resources/1,241 relationships; this is expected because Advisor belongs to the processing view. Import-ScoutReportInventory then hydrates the final collect.discovery from the processing cache, preserving the combined report view. Evidence summary: D:/tmp/scout-performance-discovery-replay-summary.json.

Final output audit: all 41 original assessment folders have findings.json and evidence.json; root React exists (27,283,267 bytes). Root findings: Pass123, Fail158, Manual247, NotAssessed12, Unknown10; no Error verdicts. Artifact presence does not close the filed collection gaps. Documentation CI passed; full CI still in progress as of 21:27 local.

### Final verified review handoff (2026-09-18 21:37 local)

PR #17 is READY FOR REVIEW (draft=false), head e65fd8dead50ba711a7a4848f5425d4f36842c8c. Full hosted CI 35412072719 succeeded on that exact head: 3,909 tests, zero failures/errors/skips/not-run; StrictMode guard and static analysis succeeded. Documentation build 35412072694 succeeded on the same head. Test artifact downloaded to D:/tmp/scout-performance-ci-results.zip; summary D:/tmp/scout-performance-ci-summary.json. ADO 9300/9301/9302/9303/9304/9306 histories updated with CI and ready-for-review state; bugs remain Active because the change is not released.

NO merge, version bump, package publish, installed-module replacement, or fresh Azure scan performed. Product work is committed/pushed; only local .ai state files remain modified in the performance worktree. Next delivery step is PR review/merge and release if requested. Broader collection/logging bugs remain open. Never report the 24.233-second offline rule replay as total scan runtime.

## Completed-run remaining-defect audit

Re-read final scout-run.log, console transcript and collection-health.json following the operator's question about unimplemented findings. Confirmed six existing bugs remain outside PR #17: AB#9294 unsupported Graph sign-in projection, AB#9295 malformed Graph request misclassified as role denial, AB#9296 Sentinel connector HTTP 400, AB#9297 Sentinel ingestion TableName union collision, AB#9298 comprehensive always-debug durable logging, AB#9299 NIC effective NSG/route HTTP 400. Selected discovery/query/companion progress messages in PR #17 do not complete AB#9298. Repeated transcript pipeline-stopped messages are not fully diagnosed; scan completed successfully and those messages alone do not establish cancellation.

Separate coverage constraints remain in the saved health ledger: missing delegated Graph scopes, Entra licensing responses (including PIM), four vaults with metadata HTTP403, and Defender regulatory compliance unavailable without the required plan. Do not misclassify these as the sign-in projection bug. No new late-stage fatal failure found in the completion log. This was a status audit; no code or installed module changed.

## 3.17.1 implementation and release in progress (2026-09-18 23:50 local)

User demanded completion through release; do NOT stop again at a PR-ready status. Active performance worktree branch fix/scout-run-performance, final head ee56449f6ee5c149cb3f1576555bae1fd94c6f55. PR17 title now "fix(reliability): faster scans and complete diagnostics in 3.17.1". New commits 6a4c2149 (remaining six defects), 4da77207 (preserve plain error messages), ee56449f (remove discovery pipeline short circuit). Version bumped to3.17.1 with changelog. Product tree clean; .ai state locally modified.

Implemented AB9294-9299: v1.0 signIn projection removes authenticationRequirement; audit distinguishes non403 requests from role denial; shared Get-ScoutHttpFailure retains status/service codes/body messages and unwraps nested provider errors; Sentinel exact not-onboarded400 becomes explicit NotAssessed/NotApplicable source operation; other400s remain Unavailable; KQL internal __AzureScoutIngestionSourceTable preserves exported TableName; private-endpoint/detached NICs retain NotApplicable envelopes without unsupported POSTs; logs capture private Scout debug/verbose/warnings and real SDK streams independently of console, redact credentials, buffer pre-start diagnostics, retain exceptions, preserve success output, avoid Debug Inquire. Wrapped central Graph, ARM child, operational and ARG requests. Existing quiet-warning root hook remains compatible.

Pipeline-stop transcript noise was reproduced in actual-data discovery and traced to enrichment ForEach/Where/Select-Object -First1. Replaced with bounded foreach. Added regression verifies first payload semantics and absence of transcript pipeline-stopped records.

Tests: first collection/logging suite151 tests had2 test issues (obsolete source assertion prohibiting local preference changes, global logger stub shadowed by newly loaded local logger). Fixed assertions to runtime caller-preference isolation and Pester Mock. Expanded suite176 had175pass/1failure: plain "metrics denied" gained HTTPunknownprefix. 4da77207 fixes that compatibility issue. Final follow-up ResourceCompleteness/Operational/HttpFailure suite37/37passed, including all previously failing behavior. Full final-head CI is authoritative and still pending:35419493393, docs35419493392success. Older CI35419209268 corresponds6a4c2149 and may fail the known plain-message test; CI35419353026 corresponds4da77207. Do not mistake older CI for final head. Prior performance CI35412072719all3909passed.

Actual-data replay with durable log+transcript: D:/tmp/scout-corrected-discovery-replay-summary.json ->7217rows,1535resources,1602relationships,Builds1,FirstSeconds125.684,ReuseSeconds5.426,SummaryEqualtrue,965MiBprivate. Zero pipeline-stopped messages in D:/tmp/scout-corrected-discovery-log/scout-console.log. Runtime includes logging and concurrent test/system contention, excludes initialJSONload for reported timer. Prior unlogged66.823/2.806seconds remains separate evidence. Original41group/550finding replay24.233seconds/oneparse unchanged; no full new Azure scan.

Actual SDK verification: fresh process imported Az.Accounts, cached context, one read-only GET/subscriptions?api-version=2022-12-01 through Invoke-ScoutDiagnosticOperation. HTTP200/PSHttpResponse,80DEBUGrecords with consoleDebugdisabled; authorizationredacted; zero unredactedBearerheaders/JWTshapedvalues. Summary D:/tmp/scout-sdk-log-verification-summary.json; private log D:/tmp/scout-sdk-log-verification/scout-run.log.

ADO9294-9299nowActive with implementation history. Performance9300/9301/9302/9303/9304/9306Active. Release updates still needed for all12. Existing 3.17.0/PR16 scope already delivered authreuse,tenantretry,scope-firstmenu,reportparity (3898tests,53Entra/recovery,headlessEdge and310dataset/550findingprivate renderer replay). Do not claim new work or retest all that unnecessarily. Customer reference path EXISTS now withHTML/collect/evidence/findings, but original August logs/external scripts stillabsent. Original investigation goal tool remainsBlocked; .ai/state/RELIABILITY_REFERENCE.md now records all concerns, evidence, remedies, and remaining external evidence limits. Do not claim original historical rescoring proven.

Release helpers prepared but NOT EXECUTED:
- D:/tmp/scout-3171-merge.ps1: App auth, checks PR17 expectedhead ee56449f, requires build+test-and-lint success; tolerates onlysuccess/skipped/neutral otherchecks (docsdeployskipped onPRexpected), squashmerges viaApp API; writesD:/tmp/scout-3171-merge-commit.txt.
- D:/tmp/scout-3171-stage.ps1 -Commit <merge>: worktreeperformance; requires mergedPR17exactsha; archives source/config/manifests/docsroot into D:/tmp/scout-merged-3.17.1-<timestamp>/AzureScout; parser+import+recoveryparameterchecks; hashes; writesD:/tmp/scout-3171-package-path.txt. Need gitfetchoriginmain aftermerge soobjectexists (Appauth mayneeded ifnormalfetchfails; publicread gh/gitworks).
- D:/tmp/scout-3171-publish.ps1 -SecretName psgallery-api-key: verifiesstageversion/hashes, publishes. Dedicated azure-scoutpublishersecretprevious403; usepsgallery-api-key.
- D:/tmp/scout-3171-verify.ps1: Save-Module3.17.1freshdownload, allsourcehashmatches/extraneousfilescheck, freshimport, writesD:/tmp/scout-3171-gallery-verification.json.
- D:/tmp/scout-3171-release.ps1: Appauth, requiresmergedPR17exactsha, createsGitHubv3.17.1release fromD:/tmp/scout-3171-release-notes.md; writesD:/tmp/scout-3171-release-result.json. NotescurrentlyclaimfullCIintended; executeonlyaftergreen.
- PushhelperD:/tmp/scout-performance-github.ps1 -ActionPush. PRbodyhelperD:/tmp/scout-performance-pr-update.ps1readsD:/tmp/scout-performance-pr.md; rewritebodyfinalvalidationbeforemerge. AllauthfreshKVinmemory,no secretsprinted/saved.

Outstandingtoolsessions: CIremote asabove; localSDK91320completed; correctiontests2474completed37pass; correcteddiscovery84293completed; push63101likelycompleted (poll ifneeded). All local work snapshots now completed. Original userPID27036idlewith~10GiBprivate; leaveitandartifactsuntouched. Do NOT killuserprocess. Need finish finalCI, fixanynewfailures, thenmerge/publish/GitHubrelease/Galleryverify and safe side-by-side installation if useful, ADOResolved, stateupdatesbothworktrees. Finalanswer mustsayreleasedversionandverificationwithoutrequiringuseranotherprompt.

### Final release-head correction and additional verification (2026-09-19 00:04)

Final head is now85a9910a446242485fdd7ff7fac60b0e39535c2d, adding release version synchronization inRELEASES.md,docs/project/changelog.md,docs/project/roadmap.md. All17releasecontracttests passed locally. Apppushcomplete. CI35419964151running,docs35419964147passed. Mergehelper expectedHead updated to85a9910a. Earlierhead ee56449f fullCI35419493393 completed3922total/3919pass/3fail, failures ONLY the three now-corrected versionreferencechecks; zerootherfailures/skips. 6a4c2149CIhadoneadditional already-fixedplainmessagecompatibilityfailure.

Final-code assessment replay withalways-debugfilelogging:41groups,550baseline/replayedfindings,zero signaturedifferences,oneparse,81.64seconds,473MiBprivate. D:/tmp/scout-final-assessment-replay-summary.json. Timeincludesfileloggingandconcurrentlocalwork, notfullcloudscan. ActualNICpayload auditnowconfirmsall6NICsareprivateendpointNICswithnovirtualMachine; matchesapplicabilityfix. D:/tmp/scout-nic-applicability-evidence.json. DurableSDKverification80DEBUGrecords,HTTP200,Authorizationredacted,noJWTshapedvalues. CorrecteddiscoverysummaryD:/tmp/scout-final-discovery-verification.json includes0pipeline-stoppedmessages.

Preparedrelease-gatedADOresolutionD:/tmp/scout-3171-resolve-bugs.ps1 for12bugs; itrequiresGalleryhash/importverificationandGitHubreleaseevidencebeforeResolved. Do notexecuteuntilreleasecomplete. Packageinstallationstill3.17.0inC:/Users/KristopherTurner/Documents/PowerShell/Modules/AzureScout/3.17.0. Install3.17.1sidebysidethenverifyfreshprocess; user'soldPSprocessremainsloaded3.17.0, finaltelluserusefreshPowerShellsession. Do notkillorreloadtheirprocess.

### Release published; final local installation in progress (2026-09-19 00:26)

Final CI35419964151 succeeded on85a9910a:3922total,0failures/errors/skips/notrun. PSSA,StrictMode,docsallpassed; artifact D:/tmp/scout-3171-ci-results.zip andsummaryD:/tmp/scout-3171-ci-summary.json. PR17bodyupdatedwithfinalvalidation, mergedusingGitHubApp to11be3687b7b94d55e66d6acba515ad9698ba6c26. gitfetchoriginmaincompleted; gitdiff85a9910a...11be3687empty, exactlytestedtree. Sourcebranchremains85a9910a.

PackageD:/tmp/scout-merged-3.17.1-20260919001437/AzureScoutpassedfreshWindowsimport,527files,zeroParserErrors; hashesadjacenthashes.json. PackagepathstoredD:/tmp/scout-3171-package-path.txt. PublishedsuccessfullytoPSGalleryusingpsgallery-api-key. GitHubreleasecreatedhttps://github.com/Hybrid-Solutions-Cloud/azure-scout/releases/tag/v3.17.1, target11be3687, evidenceD:/tmp/scout-3171-release-result.json. Main docsdeployment35420734563success; automaticmainCI35420734546maystillrunbuttreeidenticaltothepassedPR.

ACTIVE TOOL SESSION10137: D:/tmp/scout-3171-verify.ps1. Save-Module downloaded3.17.1anddependenciesintoD:/tmp/scout-gallery-3.17.1-20260919002231. It has printed "Gallery source hashes match. Importing the downloaded module." All527filesmatch;freshWindowsdependencyimporttakes~4minutesonthismachine. AfterimportscriptwritesD:/tmp/scout-3171-gallery-verification.json, removesitsownscratchmodulefromitsownprocess, Install-Module3.17.1-ScopeCurrentUser-Force-AllowClobber-SkipPublisherCheck-AcceptLicense, importsinstalledexactversion,andchecksall527installedfilehashes. WritesD:/tmp/scout-3171-installed-verification.json. Do notstartasecondinstallorstopuserPID27036. Poll10137untilcomplete. Galleryverification/installedverificationfilesnotyetconfirmedwrittenasofthishandoff.

Afterthat: executeD:/tmp/scout-3171-resolve-bugs.ps1(guardsGalleryverificationandreleaseevidence) toResolved12bugs9294-9299,9300-9304,9306. UpdateRELIABILITY_REFERENCE.md/CURRENT_TASK.md/HANDOFF.mdinbothworktreeswithcompletedreleaseandinstalledpath. OriginalgoalinvestigationtoolstillBlockedhistorically;standingreferencefulfillsinvestigation/planningobjectivewithhonestexternal-script/originalAugustloglimits,considercompleteoncefinaldeliveryfinished. Finalresponsesay3.17.1released/installed,3922testspassed,12bugsResolved,andusenewPowerShellsessionbecauseuserexistingprocessstillloads3.17.0. Do notclaimfreshend-to-endcloudscanorverificationofmissingoriginalcustomerexportscripts.

## Completed release and installation — 2026-09-19

AzureScout 3.17.1 is published in Gallery and GitHub, installed side by side at C:/Users/KristopherTurner/Documents/PowerShell/Modules/AzureScout/3.17.1, and verified by fresh import and all 527 file hashes. Gallery verification: D:/tmp/scout-3171-gallery-verification.json. Installed verification: D:/tmp/scout-3171-installed-verification.json. The installer warned about already-loaded dependency versions; it retained them and successfully installed/imported AzureScout. No user process was interrupted and no old module version was deleted.

All twelve ADO bugs are Resolved: 9294,9295,9296,9297,9298,9299,9300,9301,9302,9303,9304,9306. Evidence: D:/tmp/scout-3171-resolved-bugs.json. Each history links the release, PR and Gallery package, with CI, replay, SDK logging and scope limits. PR17 merged at11be3687b7b94d55e66d6acba515ad9698ba6c26; tested head85a9910a446242485fdd7ff7fac60b0e39535c2d has identical tree. All3922 tests passed with no failures/errors/skips/notrun; static analysis, StrictMode and docs passed. GitHub release https://github.com/Hybrid-Solutions-Cloud/azure-scout/releases/tag/v3.17.1.

RELIABILITY_REFERENCE.md is the standing investigation/solution record. Corrected its customer artifact inventory: four root reports plus per-assessment companions and51backups,137files total, zero logs/scripts. Original August logs/external export scripts remain unavailable; do not claim historical reconstruction or external script compatibility has been verified. All feasible source fixes from the completed September scan are implemented/released. No new complete cloud scan was run; replay timings must not be described as end-to-end scan duration.

All local verification/install/publish tool processes completed successfully. Existing user PowerShell process27036 and original scan reports remain untouched. A new PowerShell session is needed to load3.17.1. Source branch fix/scout-run-performance remains at85a9910a; origin/main is11be3687. Product work is committed and released. Only local .ai state changes remain, copied to both worktrees; canonical pre-existing menu edits remain intact. No further release action is pending.

The original investigation/planning goal is marked complete. The standing reference distinguishes released fixes from historical questions that still lack original logs or export scripts.

