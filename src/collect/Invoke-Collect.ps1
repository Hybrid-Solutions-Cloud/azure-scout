#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    Produce the normalized collect.json the assessment rules evaluate against.

.DESCRIPTION
    Resolves the discovery -> assessment data-shape gap (AB#5081, AB#5082). The
    existing inventory modules emit flat, Excel-oriented rows; the rule engine
    needs a nested object with SCALAR fields (so rule JSONPath never has to use
    `.length` inside a filter, which Newtonsoft does not support — AB#5083).

    This adapter runs read-only Azure Resource Graph queries and shapes the
    result into the canonical contract below. Ingestors (AzGovViz, Advisor)
    enrich `governance` / `advisor` afterward.

    Canonical shape (top-level keys the rules query):
        subscriptions[{id,name,state,tags,managementGroupLevels}], tags[]   (managementGroupLevels: AB#9300,
                       depth wiring -- the length of the subscriptions management group chain,
                       tenant root included; 1 means it hangs directly off the root; null if unread)
        networking { virtualNetworks[{id,name,location,peeringCount,ddosEnabled,encryptionEnabled}],
                     subnets[{ipUtilizationPct}],
                     azureFirewalls[{sku,tier,zoneCount,hasPolicy,threatIntelMode}],  (AB#9300 phase 4)
                     firewallPolicyRuleGroups[{policyName,priority,ruleCollectionCount,ruleCount,parseError}],
                     nsgPublicInbound[], privateDnsZones[], vpnGateways[],
                     privateEndpoints[{targetResourceId,targetProvider,targetType}],
                     applicationGateways[{sku,tier,provisioningState,wafEnabled,listenerCount,
                                           backendPoolCount,zoneCount,autoscaleMin,autoscaleMax,
                                           probeCount,sslPolicyType,sslPolicyName,
                                           sslMinProtocol}],   (AB#9300 phase 4; sslCertificates never)
                     bastionHosts[{sku,provisioningState,vnet}],
                     networkConnections[{connectionType,connectionStatus}],
                     expressRouteCircuits[{sku,circuitProvisioningState,serviceProviderProvisioningState,
                                            serviceProviderName,peeringLocation,bandwidthInMbps}],
                     frontDoors[{sku,provisioningState,enabledState,endpointCount}],
                     loadBalancers[{sku,tier,frontendIpCount,backendPoolCount,hasPublicFrontend,
                                     probeCount,ruleCount,outboundRuleCount,
                                     minFrontendZoneCount}],   (AB#9300 phase 4)
                     natGateways[{sku,idleTimeoutInMinutes,publicIpCount,subnetCount}],
                     networkInterfaces[{nsgAttached,privateIpCount}], networkWatchers[{provisioningState}],
                     publicDnsZones[{zoneType,recordSetCount}],
                     routeTables[{routeCount,subnetCount,disableBgpRoutePropagation,routes,
                                   defaultRouteNextHopType}],
                     trafficManagerProfiles[{profileStatus,trafficRoutingMethod,monitorStatus,
                                              endpointCount,dnsTtl,
                                              alwaysServeEndpointCount}],   (AB#6928 -- edge-and-delivery detail;
                     dnsTtl and alwaysServeEndpointCount AB#9300, depth wiring)
                     virtualWans[{wanType,allowBranchToBranchTraffic}],   (AB#7110, Story AB#7059,
                     Feature AB#7069, Epic AB#7099 -- 13 ordinary ARG-indexed Networking types)
                     vnetPeerings[{vnet,remoteVnetId,remoteVnetName,peeringState,
                                    allowGatewayTransit,useRemoteGateways}],
                     vpnConnections[{gatewayName,connectionType,connectionStatus,
                                      localNetworkGatewayName,localAddressPrefixes,sharedKeyPresent}],
                     localNetworkGateways[{gatewayIpAddress,addressPrefixes}],
                     virtualHubs[{addressPrefix,virtualWanName,hasExpressRouteGateway,hasVpnGateway,
                                   routingPreference,expressRouteBackedUp}],   (AB#6928 -- connectivity
                     relationship detail; the gateway flags AB#9300, depth wiring -- bools, never an id)
                     cdnProfiles[{sku,provisioningState,frontDoorId}],
                     networkManagers[{provisioningState,scopeSubscriptionCount,scopeAccesses}],
                     firewallPolicies[{sku,provisioningState,threatIntelMode,
                                        ruleCollectionGroupCount,idpsEnabled,tlsInspectionEnabled,
                                        dnsProxyEnabled,hasBasePolicy,idpsTlsDnsEnabled}],   (the last five:
                     AB#9300, depth wiring -- booleans; the CA name and Key Vault secret id never)
                     networkFunctions[{provisioningState,vendorProvisioningState,serviceKey}],
                     publicIPAddresses[{id,name,resourceGroup,location,skuName,skuTier,zoneCount,
                                         ddosProtectionMode,allocationMethod,attached}],
                     flowLogs[{id,enabled,targetResourceId,retentionEnabled,retentionDays,
                                trafficAnalytics}] }
                     (AB#7091, Story AB#7059, Feature AB#7069, Epic AB#7099 -- Networking
                     coverage-gap close-out; publicIPAddresses/flowLogs AB#9300 phase 4 -- never a
                     workspace or storage id on a flow log)
        compute    { virtualMachines[{name,location,zoneRedundant,zoneEligible,licenseType,osType,
                                       patchMode,assessmentMode,                         (AB#7109)
                                       inAvailabilitySet,unmanagedOsDisk,osDiskType,securityType,
                                       encryptionAtHost,bootDiagnostics,identityType}],  (AB#9300 phase 4)
                     virtualMachineScaleSets[{id,name,resourceGroup,location,zoneCount,
                                               orchestrationMode,automaticRepairs,upgradeMode,
                                               zoneBalance,capacity,encryptionAtHost}],  (AB#9300 phase 4)
                     avdHostPools[{id,location,hostPoolType,loadBalancerType,maxSessionLimit,
                                   startVMOnConnect,validationEnvironment,publicNetworkAccess,
                                   agentUpdateType,preferredAppGroupType}],
                     avdSessionHosts[{hostPoolName,status,agentVersion,resourceId,updateState}],
                     avdScalingPlans[{hostPoolRefCount,enabledHostPools[{id}]}],
                     avdWorkspaces[{id,location,publicNetworkAccess}] }  (AB#6819, AB#9300)
                     privateClouds[{availabilityStrategy,availabilityZone,clusterSize,
                                     expressRouteCircuitId,encryptionStatus,
                                     availabilitySecondaryZone,secondaryCircuitPresent,
                                     encryptionKeyState,encryptionKeyVersionType,internet,
                                     identitySourceCount,externalCloudLinkCount,provisioningState,
                                     dnsZoneType,extendedNetworkBlockCount,nsxPublicIpQuotaRaised,
                                     virtualNetworkIdSet,identityType}] }   (AB#6820; the extended
                     fields AB#9300, 3.18.19 -- scalars, counts and booleans from the private cloud's
                     own Resource Graph row. Never a password, licence key, thumbprint, address block,
                     endpoint, or the customer-managed key's name, version or vault URL. The private
                     cloud's CHILDREN are `domains.avs`, below.)
        management { recoveryVaults[{backupItems[]}], deployments[],
                     logAnalyticsWorkspaces[{id,location,retentionInDays,skuName,dailyQuotaGb,
                                              publicNetworkAccessForIngestion,
                                              publicNetworkAccessForQuery,disableLocalAuth,
                                              resourceContextAccess,replicationEnabled}],  (AB#9300 phase 4)
                     maintenanceConfigurations[{scope,recurEvery,startDateTime,duration,
                                                 timeZone,rebootSetting}],                (AB#7065)
                     advisorScores[{lastRefreshedScore}], automationAccounts[{sku}],
                     recoveryVaultBackupPolicies[{backupManagementType,scheduleFrequency}],
                     lighthouseDelegations[{provisioningState,authorizationCount}],   (AB#7110,
                     Story AB#7059, Feature AB#7069, Epic AB#7099)
                     automanageConfigurationProfiles[], managedApplications[{managedResourceGroupId,
                     applicationDefinitionId,provisioningState}], resourceMoverCollections[{sourceRegion,
                     targetRegion,moveType}], defenderEasmWorkspaces[{dataPlaneEndpoint,
                     provisioningState}] }   (AB#7085, Story AB#7071, Feature AB#7069, Epic AB#7099 --
                     Management and governance coverage-gap plumbing; managedGrafana is NOT here, see
                     `devops.managedGrafana` (AB#7084))
        updateManager { patchAssessments[{machineId,platform,osType,rebootPending,
                                           patchServiceUsed,startDateTime,lastModifiedDateTime,
                                           availablePatchCountByClassification}],
                         patchInstallations[{machineId,platform,osType,status,
                                              installationActivityId,installedPatchCount,
                                              failedPatchCount,pendingPatchCount,
                                              notSelectedPatchCount,excludedPatchCount,
                                              rebootStatus,maintenanceWindowExceeded,
                                              startDateTime,lastModifiedDateTime}] }
                       (AB#7107/AB#7108 -- Azure Update Manager's own `patchassessmentresources`/
                       `patchinstallationresources` Resource Graph tables, read-only, 7/30-day
                       retention respectively. A new top-level section rather than folding into
                       `management`/`compute`/`hybrid`, same reasoning as `monitor` -- the data
                       spans both Azure VMs and Arc-enabled servers, not one category's resource
                       type. `compute.virtualMachines`/`domains.hybrid.arcServers` above carry the
                       machine's own patch ORCHESTRATION config (patchMode/assessmentMode);
                       `updateManager` carries what Update Manager actually found/did.)
        security   { defenderPlans[], wafPolicies[{type,sku,provisioningState,enabledState,mode,
                     managedRuleSetCount,customRuleCount}],
                     ddosProtectionPlans[{provisioningState,protectedVNetCount,resourceGuid}],
                     applicationSecurityGroups[{provisioningState,resourceGuid}],
                     defenderAlerts[], defenderAssessments[], defenderSecureScores[] }   (AB#7063,
                     Story AB#7059, Feature AB#7069, Epic AB#7099 -- ordinary ARG-indexed
                     Networking/Security types. defenderAlerts/defenderAssessments/
                     defenderSecureScores (AB#7059) come from the same per-subscription
                     Get-ScoutSubscriptionSecurityPolicySweep call as policyComplianceStates --
                     populated only when -IncludePolicyCompliance is set, empty otherwise.
                     DefenderPricing.psd1's synthetic type duplicates defenderPlans' pricing-
                     tier-per-subscription data, so its already-collected rows are reused as the
                     source for defenderPlans rather than exposed as a second canonical key.)
        governance { managementGroups[], policyAssignments[], policyDefinitions[],
                     policySetDefinitions[], roleAssignments[], budgets[],
                     resourceLocks[], classicAdministrators[],
                     pimEligibility[{id,principalId,principalType,roleDefinitionId,
                                      roleDefinitionName,scope,scopeType,memberType,status,
                                      startDateTime,endDateTime,permanent,privilegedRole,
                                      accessType}],
                     pimEligibilityAvailable, pimEligibilityReason,
                     roleAssignmentSchedules[{id,principalId,principalType,roleDefinitionId,
                                               roleDefinitionName,scope,scopeType,memberType,
                                               status,startDateTime,endDateTime,permanent,
                                               privilegedRole,assignmentType,accessType}],
                     roleAssignmentSchedulesMeasured, roleAssignmentSchedulesReason,
                     privilegedAccessMeasured, rbacSchedulesRead }  (filled by the
                     native Governance ingestor, Import-Governance; policyDefinitions/
                     policySetDefinitions are the raw ARM REST list rows behind the
                     AZSC/Management/PolicyDefinition|PolicySetDefinition envelopes the
                     TenantWideDefinitionsOnly sweep already collects -- AB#7066.
                     The Azure RBAC schedules come from Get-ScoutRbacScheduleDataset, read once
                     per subscription by the raw pass (Get-ScoutGovernanceDataset) or, with no
                     raw pass, by Import-Governance: pimEligibility are the ELIGIBLE schedules
                     (accessType 'Eligible'); roleAssignmentSchedules are the ACTIVE ones
                     (accessType 'Standing' -- an active assignment that needed no activation,
                     `permanent` when it has no end date -- or 'Activated', an eligible
                     assignment someone elevated into). `privilegedRole` is true for Owner,
                     Contributor, User Access Administrator and Role Based Access Control
                     Administrator. Rows are an allow-list: ids, role name, scope and dates --
                     never a display name or e-mail address. pimEligibilityAvailable /
                     roleAssignmentSchedulesMeasured are true ONLY when the read answered for
                     every subscription (an empty answer counts), privilegedAccessMeasured only
                     when both did, and the *Reason fields say why not; rules gate on the flags
                     and read NotAssessed, never Fail. rbacSchedulesRead marks that the collect
                     pass already asked Azure, so Import-Governance does not ask again.)
        costCleanup { orphanedDisks[], orphanedPips[] }
        opsPosture  { diagnosticCoverage[{type,total,withDiag,coveragePct}], diagnosticCoverageMeasured }
        monitor     { dataCollectionRules[{dataCollectionEndpointId,hasLogAnalyticsDestination,dataFlowCount,immutableId}],
                      dataCollectionEndpoints[{publicNetworkAccess,configurationAccessEndpoint,immutableId}],
                      actionGroups[{enabled,groupShortName,emailReceiverCount,smsReceiverCount,webhookReceiverCount}],
                      autoscaleSettings[{enabled,targetResourceUri,profileCount}],
                      metricAlertRules[{enabled,severity,autoMitigate,scopeCount,actionGroupCount,
                                         targetResourceType}],                    (AB#9300 phase 4)
                      scheduledQueryRules[{enabled,severity,autoMitigate,kind,scopeCount}],
                      activityLogAlertRules[{enabled,scopeCount,actionGroupCount,
                                              category}],   (AB#9300 phase 4; null when no condition names one)
                      smartDetectorAlertRules[{state,severity,frequency,actionGroupCount}],
                      appInsights[{applicationType,flowType,retentionInDays,samplingPercentage,
                                    ingestionMode,publicNetworkAccessForIngestion,publicNetworkAccessForQuery,
                                    workspaceBased,disableLocalAuth,disableIpMasking}],   (AB#9300 phase 4;
                                    disableIpMasking: depth wiring -- true means IP masking is OFF)
                      workbooks[{kind,category,sourceId,version}],
                      privateLinkScopes[{accessMode,ingestionAccessMode,privateEndpointConnectionCount,
                                          scopedResourceCount}],
                      workspaceSolutions[{workspaceResourceId,planName,planPublisher,planProduct}],
                      appInsightsAvailabilityTests[{kind,enabled,frequency,timeoutSeconds,
                                                     syntheticMonitorId,testLocationCount}] }   (AB#7064,
                      Story AB#7059, Feature AB#7069 -- ordinary ARG-indexed Monitor types the
                      Monitor(20) coverage table listed as "not wired"; sits alongside
                      `opsPosture`/`management`, not folded into either. The
                      AppInsightsAvailabilityTests/AppInsightsWebTests pair share one ARM type,
                      `microsoft.insights/webtests`, distinguished only by `AdditionalFilter` in
                      their manifests (AvailabilityTests has none, i.e. every Kind; WebTests
                      filters `KIND -eq 'standard'`), so they combine into one
                      `appInsightsAvailabilityTests` query carrying `kind` per row rather than two
                      separate ARG round-trips over the same rows)
        domains     { storage{storageAccounts[{id,location,kind,networkDefaultDeny,sharedKeyAccess,
                                                 keySource,infrastructureEncryption,
                                                 publicNetworkAccess,allowCrossTenantReplication,
                                                 defaultToOAuth}],                       (AB#9300 phase 4)
                                managedDisks[{zoneCount,networkAccessPolicy,publicNetworkAccess,
                                               encryptionType}],                          (AB#9300 phase 4)
                                blobServiceProperties[{storageAccountId,deleteRetentionEnabled,
                                                        deleteRetentionDays,
                                                        containerDeleteRetentionEnabled,
                                                        containerDeleteRetentionDays,
                                                        versioningEnabled,changeFeedEnabled,
                                                        pointInTimeRestoreEnabled}],
                                blobServicePropertiesMeasured,
                                fileServiceProperties[{storageAccountId,shareDeleteRetentionEnabled,
                                                        shareDeleteRetentionDays,smbVersions,
                                                        smbChannelEncryption,
                                                        smbAuthenticationMethods}],
                                fileServicePropertiesMeasured,
                                lifecyclePolicies[{storageAccountId,premium,policyPresent,ruleCount,
                                                    enabledRuleCount,tieringRuleCount,
                                                    deleteRuleCount}],
                                lifecyclePoliciesMeasured},   (AB#9300 phase 4, batch 2 -- one ARM
                                GET per storage account, NOT Resource Graph; the *Measured flags are
                                true only when at least one GET got an answer, so a rule gates on them
                                and reports NotAssessed rather than passing on an empty list. Every
                                id is the parent's, lower-cased. smb* are the service's own strings,
                                $null meaning "all allowed". lifecyclePolicies, AB#9300 depth wiring:
                                one row per blob-capable (StorageV2, BlobStorage, BlockBlobStorage)
                                account whose managementPolicies/default GET answered -- a 404 is an
                                answer, policyPresent false and every count 0 -- carrying COUNTS of
                                rules, never a rule name, a container prefix or a filter. tiering rules
                                move blobs, versions or snapshots to Cool, Cold or Archive; delete rules
                                expire them; premium marks a premium block blob account, which has no
                                access tiers.)
                      databases{sqlServers[{id,location,minimalTlsVersion,entraOnlyAuth,identityType,
                                             cmkEnabled}],
                                sqlDatabases[{id,location,backupRedundancy,secondaryType,
                                               haReplicaCount}],
                                sqlDefenderPricing[{pricingTier}],
                                cosmosDbAccounts[{regionCount,zoneRedundantRegionCount,
                                                   automaticFailover,backupType,multiRegionWrites,
                                                   minimalTlsVersion,vnetFilterEnabled,ipRuleCount,
                                                   cmkEnabled}],
                                postgreSqlFlexibleServers[{tier,haMode,geoBackup,
                                                            backupRetentionDays,encryptionType,
                                                            entraAuth,passwordAuth,
                                                            customMaintenanceWindow}],   (depth wiring)
                                mySqlFlexibleServers[{haMode,geoBackup,backupRetentionDays,
                                                       encryptionType,storageAutoGrow}],
                                redisCaches[{sku,skuFamily,skuCapacity,zoneCount,
                                              zonalAllocationPolicy,replicasPerPrimary,
                                              minimumTlsVersion,nonSslPortEnabled,
                                              accessKeyAuthDisabled,aadEnabled,
                                              highAvailability}],
                                sqlManagedInstances[{zoneRedundant,backupRedundancy,entraOnlyAuth,
                                                      minimalTlsVersion,cmkEnabled}],      (AB#9300 phase 4)
                                sqlServerAuditing[{sqlServerId,auditingState,
                                                    azureMonitorTargetEnabled}],
                                sqlServerAuditingMeasured,
                                sqlFailoverGroups[{sqlServerId,failoverGroupCount,
                                                    automaticFailoverGroupCount,
                                                    hasAutomaticFailover,failoverPolicies}],
                                sqlFailoverGroupsMeasured,
                                redisEnterpriseDatabases[{redisEnterpriseId,name,
                                                           accessKeysAuthentication,clientProtocol,
                                                           persistenceAofEnabled,
                                                           persistenceAofFrequency,
                                                           persistenceRdbEnabled,
                                                           persistenceRdbFrequency,
                                                           geoReplicationLinkCount}],
                                redisEnterpriseDatabasesMeasured,
                                sqlBackupShortTerm[{databaseId,databaseName,sqlServerId,retentionDays,
                                                     diffBackupIntervalInHours,meetsMinimumRetention}],
                                sqlBackupShortTermMeasured,
                                sqlBackupLongTerm[{databaseId,databaseName,sqlServerId,weeklyRetention,
                                                    monthlyRetention,yearlyRetention,ltrConfigured,
                                                    timeBasedImmutability}],
                                sqlBackupLongTermMeasured,
                                sqlTde[{databaseId,databaseName,sqlServerId,state,enabled,scanState}],
                                sqlTdeMeasured,
                                sqlFirewallRules[{sqlServerId,name,ruleCount,allowAllRuleCount,
                                                   allowAzureServicesRuleCount,broadRangeRuleCount,
                                                   allowsAllInternet}],
                                sqlFirewallRulesMeasured,
                                sqlEncryptionProtector[{sqlServerId,name,serverKeyType,
                                                         customerManagedKey,autoRotationEnabled}],
                                sqlEncryptionProtectorMeasured,
                                sqlSecurityAlertPolicies[{sqlServerId,name,state,enabled,
                                                           emailAccountAdmins,retentionDays,
                                                           disabledAlertCount,emailAddressCount}],
                                sqlSecurityAlertPoliciesMeasured},   (AB#9300, 3.18.20 -- SQL policies
                                Resource Graph does not index, api-version 2025-01-01: per user database
                                (not master, not a dedicated pool for the backup policies) the short- and
                                long-term backup retention and TDE, per server the firewall rules, the
                                encryption protector and the security alert policies. sqlFirewallRules is
                                one row per server whose list answered, reduced to counts: NEVER an
                                address -- the sweep turns each rule into allows-everything, allows-Azure-
                                services and a-/8-or-wider booleans before a row exists. NEVER carried:
                                the encryption protector's Key Vault key name, uri or thumbprint, the
                                alert policy's e-mail addresses, storage endpoint or storage key.)
                                (AB#9300 phase 4, batch 2, the datasets above these -- one
                                ARM GET per SQL server / Redis Enterprise cluster. sqlServerAuditing
                                never carries the storage key, subscription or endpoint;
                                sqlFailoverGroups is one row per server whose list answered, count 0
                                when it has none, and never a partner server id;
                                redisEnterpriseDatabases never carries an access key.)
                      web{webApps[{id,location,kind,vnetIntegrated,customDomainBound,
                                    publicNetworkAccess,identityType,clientCertEnabled}],
                          appServicePlans[{zoneRedundant,instanceCount,tier}],          (AB#9300 phase 4)
                          webAppConfig[{webAppId,ftpsState,alwaysOn,healthCheckPathSet,
                                         remoteDebuggingEnabled,http20Enabled,minTlsVersion,
                                         scmMinTlsVersion}],
                          webAppConfigMeasured,
                          webAppBasicAuth[{webAppId,ftpBasicAuthAllowed,scmBasicAuthAllowed}],
                          webAppBasicAuthMeasured,
                          webAppAuth[{webAppId,name,builtInAuthEnabled,requireAuthentication,
                                       unauthenticatedClientAction,requireHttps,entraProviderEnabled,
                                       enabledIdentityProviderCount,excludedPathCount}],
                          webAppAuthMeasured},   (AB#9300 phase 4, batch 2 -- one ARM GET per
                          web app for config/web, two for the ftp and scm basic-auth policies. Never
                          app settings or connection strings; healthCheckPathSet is a boolean, the
                          path is not carried; a basic-auth field is $null when its GET returned
                          nothing. webAppAuth, AB#9300 3.18.20: one GET per web app of
                          config/authsettingsV2 (WebApps_GetAuthSettingsV2WithoutSecrets, api-version
                          2025-05-01; the POST that returns secrets is never made). Never a client id,
                          a secret setting name, an issuer URL or an excluded path -- only counts.)
                      containers{aksClusters[{id,location,networkPolicyEnabled,aadIntegrated,allPoolsZoned,
                                               tier,systemPoolMinNodes,allPoolsAutoscale,
                                               disableLocalAccounts,upgradeChannel,
                                               nodeOsUpgradeChannel,authorizedIpRangeCount,
                                               defenderEnabled,workloadIdentity,azureRbac,
                                               azurePolicyAddon}],   (azurePolicyAddon: AB#9300, depth wiring)
                                 containerRegistries[{id,subscriptionId,name,resourceGroup,sku,
                                                       adminEnabled,publicAccess}],   (id, subscriptionId: depth wiring)
                                 openShiftClusters[{provisioningState}],
                                 containerApps[{provisioningState,environmentId,minReplicas,
                                                 externalIngress,allowInsecure,identityType,
                                                 containerCount,containersWithoutAllProbes}],   (the last two: AB#9300,
                                 depth wiring -- how many containers, and how many lack a liveness, readiness or startup probe)
                                 containerAppEnvironments[{provisioningState,zoneRedundant,internal,
                                                            vnetIntegrated,publicNetworkAccess,logDestination,
                                                            logsExported}],   (the last two: AB#9300, depth wiring)
                                 containerGroups[{osType,restartPolicy}]},   (AB#7110 -- 4 ordinary
                                 ARG-indexed Containers types; AB#9300 phase 4 scalars)
                      security{keyVaults[]},
                      ai{cognitiveAccounts[{identityType,cmkEnabled}],
                         mlWorkspaces[{workspaceKind,publicAccess,identityType,cmkStatus,
                                        hbiWorkspace,v1LegacyMode}],                       (AB#6818,
                                        AB#9300 phase 4)
                         searchServices[{sku,identityType,cmkEnforcement,ipRuleCount,
                                          semanticSearch,partitionCount}]},                (AB#6818,
                                          AB#9300 phase 4)
                      security{keyVaults[],
                               attestationProviders[{status,trustModel,publicNetworkAccess}], (AB#7089)
                               appComplianceReports[{triggerType}],                        (AB#7110)
                               applicationSecurityGroups[],                                (AB#7110)
                               artifactSigningAccounts[{sku}],                             (AB#7110)
                               cloudHsmClusters[{provisioningState}],                       (AB#7110)
                               confidentialLedgers[{provisioningState,ledgerType}],         (AB#7110)
                               ddosProtectionPlans[{virtualNetworkCount}],                  (AB#7110)
                               entraDomainServices[{provisioningState}],                    (AB#7110)
                               managedHsms[{provisioningState,sku}],                        (AB#7110)
                               sentinelWorkspaces[{provisioningState}],                     (AB#7110)
                               wafPolicies[{policyType,mode}]},                             (AB#7110,
                               Story AB#7059, Feature AB#7069, Epic AB#7099)
                      identity{managedIdentities[]},                                       (AB#7110,
                               Story AB#7059, Feature AB#7069, Epic AB#7099 -- Identity had no
                               existing canonical domains section; ManagedIds is the only ARG-
                               indexed, non-Graph collector in the Identity(16) coverage gap)
                      identity{externalIdentitiesPolicy{Collected,IsServiceDefault,
                               B2BCollaborationInboundAccessType,B2BCollaborationOutboundAccessType,
                               B2BDirectConnectInboundAccessType,B2BDirectConnectOutboundAccessType,
                               InboundTrustMfa,InboundTrustCompliantDevice,
                               InboundTrustHybridAzureADJoined,TenantRestrictionsAccessType}},
                               (AB#7098, Story AB#7071, Feature AB#7069, Epic AB#7099 -- Microsoft
                               Entra External ID's default cross-tenant access policy; the ONE
                               Graph-backed field in this section, collected directly by
                               Get-ScoutExternalIdentitiesPolicy.ps1 rather than through the
                               `entra/*` manifest/inventory path -- see the note above the `entra/*`
                               exclusion list further up this header)
                      identity{conditionalAccess{Collected,Reason,securityDefaultsEnabled,
                               baselineAssessable,namedLocationsCollected,
                               policies[{id,displayName,state,source,conditions,grantControls,
                                         sessionControls,enabled,reportOnly,targetsAllUsers,
                                         targetsDirectoryRoles,targetsGuests,targetsAllApps,
                                         hasAppExclusions,targetsAzureManagement,
                                         targetsAdminPortals,targetsAvd,
                                         requiresMfa,blocks,blocksLegacyAuth,usesSignInRisk,
                                         usesUserRisk,usesLocations,
                                         requiresCompliantOrHybridDevice,hasExclusions}],
                               namedLocations[{id,displayName,locationType,isTrusted,
                                               ipRangeCount,countryCount,
                                               includeUnknownCountriesAndRegions}],
                               securityDefaultsCoverage[]},
                               directoryRoles{Collected,Reason,
                               assignments[{principalId,principalType,roleDefinitionId,roleName,
                                            directoryScopeId}],
                               eligibilityCollected,eligibilityReason,
                               eligibility[{principalId,principalType,roleDefinitionId,roleName,
                                            directoryScopeId,status,memberType,endDateTime}]}}
                               (Entra Conditional Access and directory roles -- the identity
                               controls that govern ACCESS TO Azure. Collected by
                               Get-ScoutConditionalAccessPosture.ps1 and
                               Get-ScoutDirectoryRolePosture.ps1. Source order: the rows the
                               inventory pass already read into `entraResources` (no second Graph
                               call; a failed/denied query is reported, not retried), else direct
                               Graph GETs (policies, named locations, Security Defaults), and none
                               for -Scope ArmOnly or an offline render. Never throws:
                               `Collected = $false` plus `Reason`, so a gated rule reads
                               NotAssessed. Each policy row keeps the raw conditions/grantControls/
                               sessionControls AND computed booleans a JSONPath filter can test
                               (no parentheses or `!`; a missing property never matches);
                               requiresMfa/requiresCompliantOrHybridDevice are false when the
                               grant operator is OR and any other control could satisfy the policy,
                               and `enabled` is false for report-only policies. When Security
                               Defaults are on, `securityDefaultsCoverage` holds one policy-shaped
                               row stating what they enforce, so a rule accepting either mechanism
                               unions `conditionalAccess['policies','securityDefaultsCoverage']`
                               and gates on `baselineAssessable` (Conditional Access read AND the
                               Security Defaults state known or an enabled policy present -- with
                               neither, "protected by policy or by Security Defaults" has no answer).
                               Named locations keep counts, never IP ranges. directoryRoles come
                               only from inventory rows -- `assignments` from `entra/pimassignments`
                               (the directory role ASSIGNMENT list), `eligibility` from
                               `entra/roleeligibilityschedules`, which the cached sign-in's token
                               usually lacks the scope for, so eligibilityCollected is normally
                               false -- "not read", never "nobody is eligible". No display names.)
                      ai{cognitiveAccounts[{identityType,cmkEnabled}]},
                      hybrid{arcServers[{patchMode,assessmentMode}],                        (AB#7109)
                             arcExtensions[{machineId,extensionType}],
                             azureLocalClusters[{connectivityStatus,nodeCount,clusterVersion,             (AB#6819,
                                                  softwareAssuranceStatus}],                                AB#7093)
                             logicalNetworks[{vmSwitchName,subnetCount,addressPrefix,vlan}],                (AB#6819)
                             arcSites[], azureLocalVirtualMachineInstances[{parentName,powerState}],
                             customLocations[{provisioningState,hostResourceId,hostType,namespace}],
                             arcDataControllers[{infrastructure,k8sNamespace,provisioningState}],
                             arcGateways[{provisioningState,gatewayType,gatewayEndpoint}],
                             arcKubernetes[{provisioningState,connectivityStatus,distribution,
                                             kubernetesVersion,totalNodeCount}],
                             arcResourceBridge[{provisioningState,status,distro,version,
                                                 infrastructureProvider}],
                             arcSqlManagedInstances[{provisioningState,dataControllerId,tier,
                                                      vCoresRequest,vCoresLimit}],
                             arcSqlServers[{provisioningState,version,edition,licenseType,vCore,
                                             patchLevel,azureDefenderStatus}],
                             galleryImages[{provisioningState,osType,hyperVGeneration,publisher,
                                             offer,sku,imageVersion}],
                             marketplaceGalleryImages[{provisioningState,status,osType,
                                                        hyperVGeneration,publisher,offer,sku,
                                                        imageVersion}],
                             storageContainers[{provisioningState,status,path,availableSizeGB,
                                                 containerSizeGB}],
                             azureLocalUpdateSummaries[{clusterId,clusterName,name,state,healthState,
                                                         currentVersion,currentSbeVersion,lastUpdated,
                                                         lastChecked,packageVersionCount,
                                                         updateAvailable,upToDate}],
                             azureLocalUpdateSummariesMeasured,
                             azureLocalSecuritySettings[{clusterId,clusterName,name,
                                                          securedCoreComplianceAssignment,
                                                          wdacComplianceAssignment,
                                                          smbEncryptionComplianceAssignment,
                                                          securedCoreCompliance,wdacCompliance,
                                                          dataAtRestEncrypted,dataInTransitProtected,
                                                          provisioningState,driftControlEnforced}],
                             azureLocalSecuritySettingsMeasured,
                             azureLocalArcSettings[{clusterId,clusterName,name,aggregateState,
                                                     provisioningState,connectivityEnabled,nodeCount,
                                                     connectedNodeCount,defaultExtensionCount,
                                                     allNodesConnected}],
                             azureLocalArcSettingsMeasured},   (AB#9300, 3.18.20 -- one ARM GET per
                             Azure Local cluster of updateSummaries, securitySettings and arcSettings,
                             api-version 2024-04-01. Item rows keyed by `clusterId`, each dataset with a
                             `...Measured` flag. driftControlEnforced is true only when every baseline
                             assignment the cluster names is ApplyAndAutoCorrect. NEVER carried: the Arc
                             application and object ids, the Arc resource group, node names, hardware model.)
                             (AB#7061,
                             Story AB#7059, Feature AB#7069, Epic AB#7099 -- Azure Local child
                             resources: gallery/marketplace images, storage containers, and the
                             remaining Arc-adjacent types (data controllers, gateways, Kubernetes,
                             resource bridge, SQL Server/Managed Instance) -- every one of the nine
                             is an ordinary ARG-indexed `resources`-table row, same pattern as
                             arcServers/azureLocalClusters/logicalNetworks above, not the ARM-child
                             sweep arcSites/azureLocalVirtualMachineInstances need.
                             (arcSites/azureLocalVirtualMachineInstances are ALWAYS present as
                             keys but only ever populated when the caller passes
                             -IncludeAzureLocalArm -- AB#6803, Feature AB#6747)
                      avs{clusters[{privateCloudId,privateCloudName,name,sku,clusterSize,hostCount,
                                     provisioningState,availabilityStrategy,minimumHosts,
                                     belowMinimumHosts}],
                          clustersMeasured,
                          datastores[{privateCloudId,clusterName,name,kind,status,accessible,
                                       provisioningState}],
                          datastoresMeasured,
                          placementPolicies[{privateCloudId,clusterName,name,policyType,state,
                                              enabled,affinityType,affinityStrength,
                                              azureHybridBenefitType,vmMemberCount,
                                              hostMemberCount,provisioningState}],
                          placementPoliciesMeasured,
                          maintenances[{privateCloudId,name,component,state,scheduledByMicrosoft,
                                         scheduledStartTime,readiness,estimatedDurationInMinutes,
                                         provisioningState}],
                          maintenancesMeasured,
                          addons[{privateCloudId,name,addonCount,srmEnabled,vrEnabled,hcxEnabled,
                                   arcEnabled,hcxOffer,vrsCount,failedAddonCount}],
                          addonsMeasured,
                          globalReachConnections[{privateCloudId,name,connectionCount,
                                                   connectedCount,peerCircuitCount,failedCount}],
                          globalReachConnectionsMeasured,
                          authorizations[{privateCloudId,name,authorizationCount,failedCount}],
                          authorizationsMeasured,
                          cloudLinks[{privateCloudId,name,linkCount,activeCount}],
                          cloudLinksMeasured,
                          segments[{privateCloudId,name,segmentCount,failedSegmentCount,
                                     connectedSegmentCount,dhcpSegmentCount}],
                          segmentsMeasured,
                          dhcpConfigurations[{privateCloudId,name,configurationCount,serverCount,
                                               relayCount}],
                          dhcpConfigurationsMeasured,
                          dnsServices[{privateCloudId,name,serviceCount,failedServiceCount}],
                          dnsServicesMeasured,
                          gateways[{privateCloudId,name,gatewayCount}],
                          gatewaysMeasured,
                          iscsiPaths[{privateCloudId,name,pathCount}],
                          iscsiPathsMeasured},   (AB#9300, 3.18.19 -- the CHILDREN of Azure VMware
                          Solution private clouds, which Resource Graph does not index; the private
                          clouds themselves stay `compute.privateClouds`. One ARM GET per private cloud
                          per dataset (two per cluster for datastores and placementPolicies), api-version
                          2025-09-01, read by Get-ScoutArmChildResource and shaped by
                          ConvertFrom-ScoutInventory -- there is NO KQL twin, so the typed-query path
                          declares the same keys, empty and unmeasured. Every `privateCloudId` is the
                          private cloud's resource id, lower-cased. clusters, datastores,
                          placementPolicies and maintenances are one row per child; every other
                          dataset is ONE ROW PER PRIVATE CLOUD whose list answered, with counts and
                          booleans (a count of 0 where nothing came back), so a private cloud whose
                          GET failed has no row and is never reported as lacking the thing. Each
                          `<dataset>Measured` flag is true only when a GET of that dataset was
                          answered; a rule gates on it and reports NotAssessed, never a Pass on an
                          empty list. clusters[].minimumHosts is 3, or 6 for a stretched (DualZone)
                          private cloud, and belowMinimumHosts is clusterSize below it. NEVER carried:
                          the SRM licence key, an ExpressRoute authorization key or id, a Global Reach
                          peer circuit id or key, a linked private cloud id, a storage target id,
                          host names, VM ids, IP addresses or ranges, NSX paths and DNS zone names.)
                      afd{originGroups[{profileId,profileName,name,probeRequestType,probeProtocol,
                                         probeIntervalInSeconds,healthProbeConfigured,sampleSize,
                                         successfulSamplesRequired,sessionAffinityEnabled,originCount,
                                         enabledOriginCount,privateLinkOriginCount,
                                         hasRedundantOrigins,probeGap,provisioningState}],
                          originGroupsMeasured,
                          origins[{profileId,originGroupName,name,enabled,enforceCertificateNameCheck,
                                    priority,weight,privateLink}],
                          originsMeasured,
                          endpoints[{profileId,name,enabled,provisioningState}],
                          endpointsMeasured,
                          routes[{profileId,endpointName,name,enabled,forwardingProtocol,httpsRedirect,
                                   linkToDefaultDomain,supportsHttp,supportsHttps,patternCount,
                                   customDomainCount,ruleSetCount,cacheConfigured,compressionEnabled,
                                   httpNotRedirected,forwardsOverHttpOnly}],
                          routesMeasured,
                          customDomains[{profileId,name,certificateType,minimumTlsVersion,
                                          tls12OrHigher,managedCertificate,validated,azureDnsZoneSet}],
                          customDomainsMeasured,
                          securityPolicies[{profileId,name,policyType,wafPolicySet,associationCount,
                                             associatedDomainCount}],
                          securityPoliciesMeasured},   (AB#9300, 3.18.20 -- the sub-resources of Azure
                          Front Door Standard / Premium profiles (`networking.cdnProfiles` keeps the
                          profiles), which Resource Graph does not index. One ARM GET per profile per
                          dataset, api-version 2025-04-15; origins are read once per origin group and
                          routes once per endpoint (a second parallel wave). A classic Azure CDN profile
                          is not asked. Item rows, each keyed by `profileId` (the profile's resource id,
                          lower-cased) and with a `...Measured` flag that is true only when a GET of that
                          dataset was answered. originGroups[].originCount and hasRedundantOrigins are
                          $null for a group whose origin list was not answered, never 0 / false.
                          NEVER carried: host names, origin host headers, probe paths, private link
                          targets, route patterns and origin paths, the DNS validation token, the WAF
                          policy id and the associated domain ids.)
                      integration{eventHubNamespaces[{id,location,autoInflateEnabled,skuName,capacity,
                                                       maxThroughputUnits,geoReplicaCount,
                                                       disableLocalAuth,minimumTlsVersion,
                                                       cmkKeySource,doubleEncryption}],
                                  apiManagement[{id,location,zoneCount,capacity,additionalRegionCount,
                                                  publicNetworkAccess,identityType,legacyProtocolEnabled,
                                                  legacyCipherEnabled}],   (the last two: AB#9300, depth wiring)
                                  serviceBusNamespaces[{id,location,publicAccess,tier,capacity,
                                                         zoneRedundant,geoReplicaCount,
                                                         disableLocalAuth,minimumTlsVersion,
                                                         cmkKeySource}],
                                  eventGrid[{id,name,type,publicNetworkAccess,inboundIpRuleCount,
                                              minimumTlsVersion,disableLocalAuth,zoneRedundant,
                                              identityType}],                     (AB#9300 phase 4)
                                  eventHubGeoDr[{eventHubNamespaceId,geoDrConfigured}],
                                  eventHubGeoDrMeasured,
                                  eventHubNetworkRuleSets[{namespaceId,name,defaultAction,
                                                            publicNetworkAccess,trustedServiceAccess,
                                                            ipRuleCount,virtualNetworkRuleCount,
                                                            allowsAllNetworks}],
                                  eventHubNetworkRuleSetsMeasured,
                                  eventHubAuthorization[{namespaceId,name,ruleCount,manageRuleCount,
                                                          nonRootManageRuleCount,sendListenOnlyCount}],
                                  eventHubAuthorizationMeasured,
                                  eventHubEntities[{namespaceId,namespaceName,name,partitionCount,
                                                     messageRetentionInDays,cleanupPolicy,
                                                     retentionTimeInHours,captureEnabled,
                                                     captureIntervalInSeconds,status}],
                                  eventHubEntitiesMeasured,
                                  serviceBusNetworkRuleSets[...as eventHubNetworkRuleSets],
                                  serviceBusNetworkRuleSetsMeasured,
                                  serviceBusAuthorization[...as eventHubAuthorization],
                                  serviceBusAuthorizationMeasured,
                                  serviceBusQueues[{namespaceId,namespaceName,name,maxDeliveryCount,
                                                     deadLetteringOnMessageExpiration,
                                                     requiresDuplicateDetection,requiresSession,
                                                     partitioned,lockDuration,defaultMessageTimeToLive,
                                                     maxSizeInMegabytes,forwardsMessages,
                                                     forwardsDeadLetteredMessages,status}],
                                  serviceBusQueuesMeasured,
                                  serviceBusTopics[{namespaceId,namespaceName,name,
                                                     requiresDuplicateDetection,partitioned,
                                                     defaultMessageTimeToLive,maxSizeInMegabytes,
                                                     subscriptionCount,status}],
                                  serviceBusTopicsMeasured,
                                  apimGlobalPolicy[{apimServiceId,name,policyPresent,validatesTokens,
                                                     limitsRate,filtersIp}],
                                  apimGlobalPolicyMeasured,
                                  apimApis[{apimServiceId,name,apiCount,httpAllowedApiCount,
                                             subscriptionNotRequiredApiCount,
                                             tokenAuthenticatedApiCount}],
                                  apimApisMeasured,
                                  apimNamedValues[{apimServiceId,name,namedValueCount,secretCount,
                                                    keyVaultBackedSecretCount,inlineSecretCount}],
                                  apimNamedValuesMeasured},   (AB#9300 phase 4, batch 2 -- one row per
                                  non-Basic namespace whose disasterRecoveryConfigs list answered;
                                  a boolean only, never the partner namespace. AB#9300, 3.18.20 -- ten
                                  more ARM-read datasets, api-version 2024-01-01 for Event Hubs and Service
                                  Bus and 2024-05-01 for API Management. The network rule sets are asked only
                                  of the tiers that can have one (Event Hubs Standard and above, Service Bus
                                  Premium); the authorization rules, API Management global policy, APIs and
                                  named values are summaries, one row per namespace or service whose list
                                  answered, with counts and booleans. allowsAllNetworks is the default action
                                  Allow with public network access not Disabled. NEVER carried: an allowed
                                  address or subnet id, an authorization rule's keys (a POST, never asked) or
                                  rights list, an event hub's Capture destination, a queue's forwarding
                                  targets, the global policy XML (scanned for validate-jwt, rate-limit and
                                  ip-filter, then dropped), an API's backend URL, a named value's value or
                                  Key Vault secret identifier.)
                      iot{iotHubs[{disableLocalAuth}],
                          dpsInstances[{publicAccess,allocationPolicy,linkedHubCount}],
                          digitalTwinsInstances[{publicAccess,privateEndpointConnectionCount,identityType}]},
                      analytics{synapseWorkspaces[{managedVnetEnabled}], purviewAccounts[],
                                databricksWorkspaces[{sku,managedResourceGroupId,vnetInjected,
                                                       noPublicIp,publicNetworkAccess,
                                                       requiredNsgRules}],        (AB#9300 phase 4)
                                dataExplorerClusters[{sku,state}],
                                streamAnalyticsJobs[{sku,jobState}],
                                analysisServicesServers[{sku,provisioningState,state}],
                                dataFactories[{provisioningState,publicNetworkAccess,identityType}],
                                dataShareAccounts[{provisioningState,identityType}],
                                hdInsightClusters[{clusterVersion,clusterKind,clusterState,publicNetworkAccess}],
                                powerBIEmbeddedCapacities[{sku,provisioningState,mode}],
                                fabricCapacities[{sku,state}]} }   (per-category scalars,
                      Epic AB#5056; databricksWorkspaces/dataExplorerClusters/streamAnalyticsJobs
                      AB#7110 -- 3 ordinary ARG-indexed Analytics types; analysisServicesServers
                      through fabricCapacities AB#7082 -- Analytics coverage-gap closeout, Story
                      AB#7059, Feature AB#7069, Epic AB#7099)
        advisor[]                                                                   (filled by ingest)
        finops     { available, moduleAvailable, costRows[], anomalies[], blockedSubscriptions[],
                     reservations[], reservationRecommendations[] }  (reservations from ARM/ARG
                     here; available/costRows/anomalies/blockedSubscriptions filled by the
                     Import-ScoutCostInventory ingest, AB#6826)
        devops     { available, attempted, projects[], pipelines[], repositories[],
                     serviceConnections[], agentPools[], managedPools[], devCenters[],
                     loadTesting[], chaosExperiments[], playwrightTesting[],
                     apiConnections[], appConfigurationStores[{sku}],
                     deploymentEnvironmentTypes[], devBoxPools[{licenseType}],
                     devCenterNetworkConnections[{domainJoinType}],
                     devTestLabs[], labServicesLabs[] }  (managedPools through playwrightTesting,
                     and apiConnections through labServicesLabs, from ARM/ARG here;
                     available/attempted/projects through agentPools filled by the
                     Import-ScoutDevOpsCapability ingest, AB#6827; apiConnections..labServicesLabs
                     added AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099 -- these are
                     ordinary ARG-indexed ARM types, distinct from the org-level `devops/*`
                     Azure DevOps REST surface (projects[]/pipelines[]/etc above) which stays
                     out of scope for this ARG-only plumbing pass)

    Read-only throughout.

.NOTES
    Tracks ADO AB#5081, AB#5082 (Feature AB#5024). Every scalar the rules need
    (peeringCount, zoneRedundant, ipUtilizationPct, coveragePct) is computed here
    in KQL so no rule has to compute array lengths at evaluation time.

    AB#5057 follow-up: extended per-domain collectors so previously-manual CAF/WAF
    rules can assert against real ARG scalars instead of a human review. Every new
    field below was verified against a documented ARM property (or, for
    Microsoft.AzureStackHCI/clusters, the SDK-level enum) via Microsoft Learn before
    being added — sub-resources that Resource Graph does not index (SQL firewall
    rules/auditing/TDE, storage blob-service/management-policy settings, Synapse
    firewall rules, DPS enrollment groups) were deliberately left out; those rules
    stay manual.

    AB#5068/5071/5075 follow-up (Databases/Analytics/IoT rule-depth pass): added
    `sqlDefenderPricing` (Microsoft.Security/pricings, "SqlServers" plan — queried
    from the `SecurityResources` ARG table, not the default `Resources` table),
    `purviewAccounts` (Microsoft.Purview/accounts), and `iotHubs.disableLocalAuth`
    (documented IotHubProperties field). Each was confirmed present in the Azure
    Resource Graph supported-tables-and-resource-types reference before being added.
    Still deliberately NOT ARG-collectable (confirmed absent from that same
    reference) and left manual: SQL TDE/auditing/firewall-rules child resources,
    Data Factory/Synapse pipeline linked-service definitions, Synapse workspace
    firewall rules, DPS enrollment groups, per-device IoT credential type, and any
    metric- or Monitor-backed signal (IoT Hub throughput right-sizing).

    AB#330 follow-up (IoT deep coverage: Device Provisioning Service, Digital
    Twins, Edge): added `domains.iot.dpsInstances` (Microsoft.Devices/
    provisioningServices — confirmed ARG-indexed, entry 473 in the ARG
    supported-tables-and-resource-types reference) projecting `publicAccess`,
    `allocationPolicy` (documented IotDpsPropertiesDescription fields) and
    `linkedHubCount` (`array_length(properties.iotHubs)` — a COUNT only; the
    array's `connectionString` entries are secrets and are never projected), and
    `domains.iot.digitalTwinsInstances` (Microsoft.DigitalTwins/
    digitalTwinsInstances — confirmed ARG-indexed, entry 491 in that same
    reference) projecting `publicAccess`, `privateEndpointConnectionCount`
    (`array_length(properties.privateEndpointConnections)`, a top-level
    resource property, not a sub-resource join) and `identityType` (`identity`
    is a top-level Resource Graph column, same pattern as
    `cognitiveAccounts.identityType`). `networking.privateEndpoints` needed no
    change — its `targetProvider`/`targetType` projection is already
    type-agnostic, so PEs pointed at either new resource type are picked up by
    the existing query.

    AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- collector-payload wiring audit
    follow-up. `docs/reference/collector-payload-coverage.md` (AB#7060) found 165 of 242 shipped
    collector manifests never reach this file's output. A first pass (Part 1) wired 20 ordinary
    ARG-indexed types: Networking (13: applicationGateways, bastionHosts, networkConnections,
    expressRouteCircuits, frontDoors, loadBalancers, natGateways, networkInterfaces,
    networkWatchers, publicDnsZones, routeTables, trafficManagerProfiles, virtualWans),
    Containers (4: openShiftClusters, containerApps, containerAppEnvironments,
    containerGroups), Analytics (3: databricksWorkspaces, dataExplorerClusters,
    streamAnalyticsJobs).

    This is Part 2 of the
    docs/reference/collector-payload-coverage.md wiring audit, sweeping Databases/DevOps/
    Identity/Management/Security/Storage/Web (Part 1, AB#7061/7064, covered Networking/
    Containers/Analytics/Hybrid/Monitor). Every type added below is an ordinary ARG-indexed
    `resources`-table row -- verified against the Azure Resource Graph
    supported-tables-and-resource-types reference before being added, same standard as every
    other query in this file. Deliberately EXCLUDED from this pass (confirmed non-ARG or
    synthetic, not a plumbing gap):
      - `entra/*` Identity manifests (AdminUnits, AppRegistrations, ConditionalAccess,
        CrossTenantAccess, DirectoryRoles, Domains, ExternalIdentities, Groups, Licensing,
        ManagedIdentities (the Graph-scoped manifest, distinct from `ManagedIds`/
        `microsoft.managedidentity/userassignedidentities` below), NamedLocations,
        PIMAssignments, RiskyUsers, SecurityPolicies, ServicePrincipals, Users) -- Microsoft
        Graph API, not ARM/ARG, so none of them gets a KQL entry in `$q` below. ExternalIdentities
        (AB#7098) is the one exception that still reaches this file's OUTPUT: it is collected by a
        direct `Get-ScoutExternalIdentitiesPolicy.ps1` call, the same live-REST-call pattern
        `Get-ScoutDefenderPlanSweep.ps1` already established for Defender, and folded into
        `domains.identity.externalIdentitiesPolicy` below -- see that block for why. Conditional Access,
        named locations, Security Defaults and the directory role assignments/eligibility
        (`entra/conditionalaccesspolicies`, `entra/namedlocations`, `entra/securitydefaults`,
        `entra/pimassignments`, `entra/roleeligibilityschedules`) reach this file's OUTPUT too, as
        `domains.identity.conditionalAccess` and `domains.identity.directoryRoles` -- the identity
        controls that govern access to Azure -- from the inventory pass's own rows or one direct
        Graph read. Every OTHER `entra/*` manifest still reaches only the Excel/PPTX inventory
        export (Start-ScoutEntraExtraction), not this file.
      - `devops/*` org-level DevOps manifests (DevOpsAgentPools, DevOpsPipelines,
        DevOpsProjects, DevOpsRepositories, DevOpsServiceConnections) -- Azure DevOps REST
        API, not ARM/ARG; the `devops` canonical section's `agentPools`/`projects`/etc
        stubs above are what the Import-ScoutDevOpsCapability ingest fills.
      - Defender for Cloud manifests (DefenderAlerts, DefenderAssessments, DefenderPricing,
        DefenderSecureScore) and PolicyComplianceStates -- all resolve to the synthetic
        `AZSC/Subscription/SecurityPolicySweep` type (Get-ScoutDefenderPlanSweep), already
        covered by `security.defenderPlans`; the additional per-alert/assessment detail is
        a different, non-plumbing ticket.
      - PolicyDefinitions/PolicySetDefinitions/CustomRoleDefinitions -- synthetic
        `AZSC/Management/*` types; MaintenanceConfigurations (Azure Update Manager) --
        already in flight on a separate branch (AB#7065/AB#7107-7109). None re-wired here
        to avoid duplicating that work.
      - RecoveryVault (`microsoft.recoveryservices/vaults`) -- NOT a gap: the
        `management.recoveryVaults` key already reaches the payload end-to-end (AB#6895/
        AB#6896), just via a shape-only path with no `$q` entry (documented at its
        assignment site below); the coverage doc's static string-match audit cannot see
        that path and reports a false negative.
      - The entire Migration(4) category (AzureMigrateAssessments, AzureMigrateDiscoverySites,
        DataBox, StackEdge) -- NOT a gap: `domains.migration.migrateProjects`/
        `migrationServices`/`discoverySites` (AB#6830/6831/6832, already on main) match
        these exact resource types via `type in~ (...)`/`type startswith` KQL, which the
        coverage doc's literal-substring audit script does not recognize as covering them.
        Verified by direct inspection of this file, not re-wired.

    AB#9300 phase 4 (batch 1) -- automatable properties for the assessment rules. Collection
    only: no rule file reads these yet. Every property path below was checked against the ARM
    template reference for its type before being added, and every dataset is built TWICE -- the
    KQL in `$q` below and the shaping in ConvertFrom-ScoutInventory.ps1 -- field for field, with
    tests/Collect.SinglePassInversion.Tests.ps1 and tests/CollectorCollapse.Tests.ps1 holding the
    two together. Rules this batch makes automatable: zones / HA / failover (cosmos regions,
    flexible-server HA, SQL MI zoneRedundant, Redis, App Service plans, AKS system pools,
    Application Gateway, load balancer frontends, APIM, Service Bus / Event Hubs, Container Apps,
    managed disks, VMs, VM scale sets, public IPs), backup and geo-redundancy, authentication
    (Entra-only SQL, local-auth off, shared-key off), TLS floors, customer-managed keys,
    exposure (public network access, ingress, IP rule counts) and Monitor coverage.
    Two bugs fixed on the way: classic `microsoft.cache/redis` carries its SKU at
    properties.sku.name (the top-level `sku` is absent, so `redisCaches[].sku` was always empty
    for it), and `azureFirewalls[].sku` is only AZFW_VNet / AZFW_Hub -- the Standard / Premium /
    Basic tier is `tier`. Four datasets are new: networking.publicIPAddresses,
    networking.flowLogs, compute.virtualMachineScaleSets, domains.integration.eventGrid.
    What this batch NEVER projects (the secret-bearing or identifying properties beside each
    field): Redis `redisConfiguration` (storage connection strings; only the single key
    `aad-enabled` is read), Application Gateway `sslCertificates`, Container Apps
    `configuration.secrets`, the Container Apps environment `logAnalyticsConfiguration.sharedKey`,
    Event Hubs / Service Bus `encryption.keyVaultProperties`, SQL administrator sid / tenantId /
    login, an unmanaged VM disk's `vhd.uri`, a flow log's workspace / storage ids, and the IP
    ranges behind every `*IpRuleCount` / `authorizedIpRangeCount`. Booleans stand in for the
    values they would otherwise expose (`unmanagedOsDisk`, `vnetInjected`, `workspaceBased`,
    `cmkEnabled`, `hasPolicy`). A count over a child array is `array_length`; a count that has to
    inspect each element (`zoneRedundantRegionCount`, `minFrontendZoneCount`, activity-log
    `category`) uses mv-apply over the array swapped for a one-element placeholder when it is
    absent or empty, so the parent resource can never vanish (AB#6845).

    AB#9300 phase 4 (batch 2) -- settings the Well-Architected service guides check that Resource
    Graph does not carry, read with one ARM GET per resource by Get-ScoutArmChildResource and
    shaped by ConvertFrom-ScoutInventory (so, unlike batch 1, there is NO KQL twin -- they exist
    only on the Inventory path, and only when the ARM-child sweep ran). Eight datasets:
    domains.storage.blobServiceProperties / fileServiceProperties, domains.databases.
    sqlServerAuditing / sqlFailoverGroups / redisEnterpriseDatabases, domains.web.webAppConfig /
    webAppBasicAuth, domains.integration.eventHubGeoDr. Each is keyed by the PARENT's resource id
    (lower-cased) and has a sibling `<dataset>Measured` flag that is true only when a GET of that
    dataset got an answer -- a rule gates on it and reports NotAssessed, never a Pass on an empty
    list. The same batch widens the diagnostic-settings sweep to 14 more parent types, which
    diagnosticCoverage picks up with no change here. What this batch NEVER reads or projects: a SQL
    auditing policy's storageAccountAccessKey / storageAccountSubscriptionId / storageEndpoint,
    a web app's app settings and connection strings (and the health-check path itself), a failover
    group's partner server ids, an Event Hubs pairing's partner namespace, a Redis Enterprise
    database's access keys and linked-database ids. Those are dropped at the GET, before any row
    exists -- see $SafeChildPropertyPaths in Get-ScoutArmChildResource.ps1.

    AB#9300, 3.18.19 -- Azure VMware Solution. A private cloud (microsoft.avs/privateclouds) IS
    Resource Graph indexed, so `compute.privateClouds` already carried its own properties; this
    release adds the rest of what the Microsoft.AVS provider exposes. Two parts. (1) The private
    cloud's extended properties, which ARE in its Resource Graph row: the second zone and circuit of a
    stretched cloud, provisioning state, DNS zone type, a count of extended network blocks, the NSX
    public IP quota, whether a virtual network id is set (a Gen 2 cloud), the managed identity type
    and the customer-managed key's health -- projected by the typed `privateClouds` query and by
    ConvertFrom-ScoutInventory field for field, like every other typed dataset. (2) The private cloud's
    CHILDREN, which Resource Graph does not index, under a new canonical section `domains.avs`
    (documented in the contract above): thirteen datasets read with one ARM GET per private cloud
    (two per cluster for datastores and placement policies) by Get-ScoutArmChildResource, shaped by
    ConvertFrom-ScoutInventory, with a `...Measured` flag each. Part (2) has no KQL twin, so the typed-
    query path declares the same keys empty and unmeasured. Nothing here reads a credential: the
    vCenter and NSX passwords, the identity sources' passwords, the SRM licence key, ExpressRoute
    authorization keys, the Global Reach peer key and circuit id are never projected, and the child
    rows are built from an allow-list so a key that sits in a list response cannot reach a row.
    The private cloud's diagnostic setting (VMware syslog) joins the diagnostic sweep, so
    `opsPosture.diagnosticCoverage` has a `microsoft.avs/privateclouds` row. Discovery: the discovery
    index lists an AZSC/* row only as enrichment of a base resource with the same id, so a child with
    no Resource Graph row would never be discovered; Get-ScoutRawInventory therefore mirrors each swept
    child under its real ARM type (ConvertTo-ScoutChildDiscoveryResource), and the index lists it under
    Compute. The mirror is skipped by ConvertFrom-ScoutInventory and feeds no worksheet.

    Deliberately NOT collected here, confirmed absent/out of scope after
    checking the ARM template references before writing this note:
      - DPS enrollment groups (individualEnrollments/enrollmentGroups) — a
        data-plane child store, not a distinct ARM resource type Resource Graph
        indexes (unchanged from the AB#5057 finding; CAF-IOT-03 stays manual).
      - `Microsoft.DigitalTwins/digitalTwinsInstances/endpoints` (the
        EventGrid/EventHub/ServiceBus routing-endpoint child resource) — listed
        in the Microsoft.DigitalTwins resource-type/version reference as its
        own ARM resource type, but it does NOT appear in the Resource Graph
        supported-tables-and-resource-types reference (only the parent
        `digitalTwinsInstances` type does), so it is not ARG-queryable; stays
        manual.
      - An "IoT Edge-enabled hub" indicator — checked the full IotHubProperties
        template reference and found NO Edge-specific field on
        Microsoft.Devices/IotHubs itself. Edge is a per-device concept
        (`capabilities.iotEdge` on a device twin, in the Registry Manager /
        Device Twin data plane), not a hub-level ARM property, so there is
        genuinely nothing honest to add here — not even a coarse/existence
        signal. Left as a documented manual rule (CAF-IOT-12) rather than
        inventing a proxy field.

    Parameter wiring (this pass):
      - `-ManagementGroupId`, when supplied, is passed as `-ManagementGroup` to
        every `Search-AzGraph` call so Collect is actually scoped, not tenant-wide.
        Omitted entirely when not supplied (preserves current tenant-wide behavior).
      - `-Categories` now really filters which ARG queries run. Each query below is
        tagged in `$queryCategories` with the manifest `Collect` category name(s)
        whose rule files reference its output path (cross-checked against every
        `src/assess/rules/*.yaml` `query:` field) — including cross-domain
        references (e.g. `waf.security` needs `domains.databases.sqlServers`, so
        `sqlServers` is tagged both `Databases` and `Security`). `subscriptions` is
        always collected (base data every rule set / the canonical shape needs). A
        `'*'` entry, an empty list, or omitting `-Categories` runs every query
        (unchanged full-collect behavior).

    Collector/pipeline resilience (AB#397/398/399/400/401):
      - `subscriptions` is always collected FIRST (regardless of hashtable
        enumeration order) so its subscription-id list is available as a fallback
        scope for every other query.
      - AB#397: if a tenant/MG-wide batch query throws (DNS blip, expired token,
        any other transient ARG/ARM error), it is retried ONE SUBSCRIPTION AT A
        TIME using the subscription list above. A subscription that still fails on
        retry logs a warning naming that subscription and is skipped — the OTHER
        subscriptions' rows for that same query are still collected and returned.
        Only a query that fails with no subscription list available at all (i.e.
        the `subscriptions` query itself failed) degrades to an empty result for
        that query, same as before this change.
      - AB#398: an `AuthorizationFailed` error on a query scoped to
        `-ManagementGroupId` gets a specific, actionable warning naming the
        management-group Reader-role requirement, instead of a bare ARG exception.
      - AB#399: a small set of documented, known-false ARG/ARM errors (a resource
        provider reported as "not registered" on a subscription that Resource Graph
        can still query successfully) are logged at Verbose and treated as
        non-errors — no per-subscription retry, no warning noise.
      - AB#400: `firewallPolicyRuleGroups`' nested rule-collection/rule structure is
        walked in PowerShell (not KQL) with a try/catch PER GROUP — one malformed
        group is recorded with `parseError` set and the run continues; it never
        blanks out the other, well-formed rule-collection groups in the same run.
      - AB#401: if literally every collected query returns zero rows, a diagnostic
        warning is emitted suggesting the likely causes (missing Reader RBAC, wrong
        subscription/tenant context, an empty/inaccessible `-ManagementGroupId`, or
        a `-Categories` filter that matched nothing) instead of silently handing an
        empty dataset to the report layer.
      - AB#405: when `Write-ScoutProgress` (src/Write-ScoutProgress.ps1) is loaded in
        the calling session, each query reports phase progress through it. The call
        is guarded by `Get-Command` so Collect has zero hard dependency on that
        helper — a session that never loaded it behaves exactly as before.

    AB#5639 (Epic AB#5638) added `Get-ScoutRawInventory.ps1` — `src/collect`'s own Resource
    Graph raw pass (SkipToken paging, 1000-subscription batching, throttling backoff) — plus
    `Get-ScoutApiResources.ps1` / `Get-ScoutVmQuotas.ps1` / `Get-ScoutVmSkuDetails.ps1` /
    `Get-ScoutCostInventory.ps1` for the non-ARG sources, but nothing called any of them:
    v2.7.0 shipped them as capability only.

    AB#5648 (this pass) inverts the dependency and makes them the real source:

      - `-Source Inventory` is now the DEFAULT. With no `-FromInventory` handed in,
        Invoke-Collect calls `Get-ScoutRawInventory` itself — three Resource Graph
        round-trips (`resourcecontainers`, `resources`, `networkresources`) — and shapes all
        34 derivable queries from those rows via `ConvertFrom-ScoutInventory`. Only
        `sqlDefenderPricing` still issues a typed query, because it reads the
        `SecurityResources` table (`microsoft.security/pricings`) which no inventory pass
        collects. A default assessment-only collect therefore costs 4 ARG round-trips
        instead of 35.
      - `-Source TypedQueries` runs the KQL pack below exactly as v2.7.0 did. It is kept as
        the reference implementation (the per-field source of truth
        `ConvertFrom-ScoutInventory` is verified against) and as an escape hatch, not as a
        path the product takes by default.
      - `-FromInventory` is unchanged and still wins over both: a combined inventory +
        assessment run reuses the rows the inventory pass already fetched.

      TRADE-OFF, stated plainly: the round-trip COUNT drops from 35 to 4, but the raw pass
      transfers the full `properties` bag for every resource in scope, where the typed
      queries transferred narrow projections. On a large estate the number of 1000-row PAGES
      can therefore go up even though the number of queries goes down, and `-Categories` no
      longer reduces what is fetched (it still filters what is shaped and returned). This is
      the same shape of trade the combined-run `-FromInventory` path has made since v2.5.0.
      `-Source TypedQueries` remains available for a narrow, single-category collect where
      projection size matters more than call count.

    `scripts/Get-CollectorResourceTypeMap.ps1` derives, from the 174 shipped definitions,
    which ARM types (and which non-ARG synthetic types, e.g. `AZSC/VM/Quotas`) they depend on
    — the cross-check for how much of that surface `src/collect` covers.
#>
function Invoke-Collect {
    [CmdletBinding()]
    param(
        [string[]] $Categories = @('*'),
        [ValidateSet('All', 'ArmOnly', 'EntraOnly')]
        [string]   $Scope = 'All',
        [string]   $ManagementGroupId,
        [string]   $TenantID,

        # AB#5543 — the result of Start-AZSCGraphExtraction from an inventory pass that already
        # ran in this invocation. When supplied, every query below that can be satisfied from
        # those already-fetched rows is shaped locally instead of re-querying Azure, so a
        # combined inventory + assessment run collects once rather than twice. Omitted, the
        # source is decided by -Source below.
        [object]   $FromInventory,
        [object]   $DiscoveryContext,

        # AB#5648 — where the 34 derivable queries get their rows from when no -FromInventory
        # was handed in.
        #   Inventory     (default) run ONE raw pass here (Get-ScoutRawInventory) and shape it.
        #   TypedQueries            run the KQL pack below, one query per result set (v2.7.0
        #                           behaviour, kept as the reference implementation).
        [ValidateSet('Inventory', 'TypedQueries')]
        [string]   $Source = 'Inventory',

        # Render an inventory pass that has already completed without making any additional
        # ARG, ARM, or Graph calls.  Datasets ConvertFrom-ScoutInventory cannot derive from the
        # supplied rows remain empty instead of falling back to their live collectors.
        [switch]   $OfflineFromInventory,

        # AB#6792/#6793/#6794 (Feature AB#6744) -- opt-in, and deliberately so: the compliance-
        # state sweep (Get-ScoutSubscriptionSecurityPolicySweep, one Get-AzPolicyState call per
        # subscription) is the SAME call an inventory run already makes when -SecurityCenter is
        # requested; every other assessment must not start paying for it on every run. Only
        # Invoke-ScoutAssessmentCore sets this, and only for the 'Assess: Compliance' entry.
        [switch]   $IncludePolicyCompliance,

        # AB#6803 (Feature AB#6747, Epic AB#6454) -- opt-in for the same reason as
        # -IncludePolicyCompliance above: collecting `arcSites` costs the FULL per-subscription
        # ARM REST sweep (Get-ScoutApiResources without -DefinitionsOnly -- resource health,
        # managed identities, advisor score, reservation recommendations, THEN Arc sites, plus
        # the policy-assignment POST), not the two-call -DefinitionsOnly sweep every other
        # assessment pays, and collecting `azureLocalVirtualMachineInstances` costs one ARM GET
        # per Arc-enabled server in the estate (Get-ScoutArmChildResource's per-parent sweep).
        # Both are real, non-trivial Azure costs that only the 'WAF: Azure Local' assessment
        # should pay -- Invoke-ScoutAssessmentCore sets this only when that assessment (or
        # another declaring the same manifest flag) is selected.
        [switch]   $IncludeAzureLocalArm,

        # Issue #102 -- opt-in, set by Invoke-ScoutAssessmentCore only when a chosen assessment
        # declares the 'AdvisorScores' ingest. Adds one Resource Graph round-trip (`advisorresources`,
        # Medium and High impact) to this function's own raw pass and attaches the result as
        # `advisor` / `advisorAvailable`, shaped exactly as the combined run shapes the inventory
        # pass's rows. Ignored with -FromInventory (the rows are already in that inventory).
        [switch]   $IncludeAdvisories
    )
    if ($OfflineFromInventory -and -not $FromInventory) {
        throw '-OfflineFromInventory requires -FromInventory.'
    }
    if (-not $OfflineFromInventory -and -not (Get-Command Search-AzGraph -ErrorAction SilentlyContinue)) {
        Import-Module Az.ResourceGraph -ErrorAction Stop
    }

    # ---- read-only KQL producing SCALAR fields the rules filter on ----
    $q = @{
        # AB#9300 (depth wiring): managementGroupLevels is how many management groups sit between the
        # subscription and the tenant, root included (properties.managementGroupAncestorsChain). 1 means
        # the subscription hangs directly off the tenant root group, which is where Azure puts a new
        # subscription -- i.e. it was never assigned to a management group. array_length is null when
        # the chain is absent, so an unreadable chain is never reported as 0.
        subscriptions = @'
resourcecontainers
| where type =~ "microsoft.resources/subscriptions"
| project id = subscriptionId, name, state = tostring(properties.state), tags,
          managementGroupLevels = array_length(properties.managementGroupAncestorsChain)
'@
        virtualNetworks = @'
resources
| where type =~ "microsoft.network/virtualnetworks"
| extend peeringCount = array_length(properties.virtualNetworkPeerings)
| extend ddosEnabled  = tobool(properties.enableDdosProtection)
// id/location (AB#9300 phase 4) so a rule can name the network; encryptionEnabled is the documented
// VNet-encryption flag (properties.encryption.enabled), tobool so a VNet that never set it stays null.
| extend encryptionEnabled = tobool(properties.encryption.enabled)
| project id, name, resourceGroup, subscriptionId, location, peeringCount, ddosEnabled, encryptionEnabled
'@
        subnets = @'
resources
| where type =~ "microsoft.network/virtualnetworks"
| mv-expand subnet = properties.subnets
| extend prefix = tostring(subnet.properties.addressPrefix)
| extend total = toint(exp2(32 - toint(split(prefix,"/")[1]))) - 5
| extend used  = array_length(subnet.properties.ipConfigurations)
| project vnet = name, subnet = tostring(subnet.name), prefix, total, used,
          ipUtilizationPct = iff(total > 0, round(todouble(used) / total * 100, 1), todouble(0))
'@
        # AB#9300 phase 4: properties.sku.name is only AZFW_VNet/AZFW_Hub, so the Standard/Premium/Basic
        # tier a rule needs is properties.sku.tier. zoneCount comes from the top-level `zones` column.
        # hasPolicy is a bool only (the policy id itself is never projected).
        azureFirewalls = @'
resources | where type =~ "microsoft.network/azurefirewalls"
| project name, resourceGroup, subscriptionId, sku = tostring(properties.sku.name),
          tier = tostring(properties.sku.tier),
          zoneCount = array_length(zones),
          hasPolicy = isnotempty(tostring(properties.firewallPolicy.id)),
          threatIntelMode = tostring(properties.threatIntelMode)
'@
        # AB#400: firewall policy rule-collection groups. The nested rule-collection/rule
        # array is intentionally left as a dynamic column here (`ruleCollections`) rather
        # than walked with KQL mv-expand — the PowerShell-side parse below handles a
        # malformed/unexpected group's shape per-group instead of per-run (see NOTES).
        firewallPolicyRuleGroups = @'
resources
| where type =~ "microsoft.network/firewallpolicies/rulecollectiongroups"
| extend policyName = tostring(split(id, "/")[8])
| project name, resourceGroup, subscriptionId, policyName,
          priority = toint(properties.priority), ruleCollections = properties.ruleCollections
'@
        vpnGateways = @'
resources | where type =~ "microsoft.network/virtualnetworkgateways"
| project name, resourceGroup, gatewayType = tostring(properties.gatewayType),
          sku = tostring(properties.sku.name), activeActive = tobool(properties.activeActive),
          bgp = tobool(properties.enableBgp)
'@
        privateEndpoints = @'
resources | where type =~ "microsoft.network/privateendpoints"
// AB#5057: expose the linked-service target so per-domain rules (CAF-AI-04,
// CAF-IOT-05, ...) can test "does this account/hub have a dedicated PE" without
// a full cross-table join. ARG mv-expand only supports kind=bag|array (no outer),
// so take the first connection instead — preserves endpoints with no connection
// row, keeping the plain existence-count rules ($.networking.privateEndpoints[*])
// unaffected. PEs carry exactly one privateLinkServiceConnection in practice.
| extend conn = coalesce(properties.privateLinkServiceConnections[0], properties.manualPrivateLinkServiceConnections[0])
| extend targetResourceId = tostring(conn.properties.privateLinkServiceId)
| extend targetProvider = tolower(tostring(split(targetResourceId, "/")[6]))
| extend targetType = tolower(tostring(split(targetResourceId, "/")[7]))
| project name, resourceGroup, subscriptionId, targetResourceId, targetProvider, targetType
'@
        privateDnsZones = @'
resources | where type =~ "microsoft.network/privatednszones"
| project name, resourceGroup, subscriptionId
'@
        nsgPublicInbound = @'
resources
| where type =~ "microsoft.network/networksecuritygroups"
| mv-expand rule = properties.securityRules
| where rule.properties.access =~ "Allow" and rule.properties.direction =~ "Inbound"
      and (rule.properties.sourceAddressPrefix in ("*","0.0.0.0/0","Internet"))
| project nsg = name, resourceGroup, rule = tostring(rule.name),
          port = tostring(rule.properties.destinationPortRange)
'@
        # ---- AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Networking(13)
        # coverage gap. Every type below is an ordinary ARM resource confirmed against the
        # Azure Resource Graph supported-tables-and-resource-types reference; every projected
        # field is a documented top-level or `sku`/`properties` scalar, no sub-resource joins.
        # AB#6928 extends the AB#7110 projection with edge-and-delivery scalars: wafEnabled is
        # true only when the tier is WAF-capable AND either the classic WAF config is enabled or
        # a firewall policy is attached; listener/backend counts stay array_length scalars
        # (AB#5083 -- never a raw array a rule would .length).
        applicationGateways = @'
resources | where type =~ "microsoft.network/applicationgateways"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(properties.sku.name), tier = tostring(properties.sku.tier),
          provisioningState = tostring(properties.provisioningState),
          wafEnabled = tostring(properties.sku.tier) contains "WAF"
                       and (coalesce(tobool(properties.webApplicationFirewallConfiguration.enabled), false)
                            or isnotempty(tostring(properties.firewallPolicy.id))),
          listenerCount = array_length(properties.httpListeners),
          backendPoolCount = array_length(properties.backendAddressPools),
          // AB#9300 phase 4 (zones / autoscale / probes / TLS policy). sslCertificates is NEVER
          // projected (it carries certificate data); only the policy that governs TLS is.
          zoneCount = array_length(zones),
          autoscaleMin = toint(properties.autoscaleConfiguration.minCapacity),
          autoscaleMax = toint(properties.autoscaleConfiguration.maxCapacity),
          probeCount = array_length(properties.probes),
          sslPolicyType = tostring(properties.sslPolicy.policyType),
          sslPolicyName = tostring(properties.sslPolicy.policyName),
          sslMinProtocol = tostring(properties.sslPolicy.minProtocolVersion)
'@
        # AB#6928: the owning VNet parsed from the ipConfiguration subnet id
        # (/subscriptions/../virtualNetworks/<vnet>/subnets/<subnet> -- segment index 8).
        bastionHosts = @'
resources | where type =~ "microsoft.network/bastionhosts"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), provisioningState = tostring(properties.provisioningState),
          vnet = tostring(split(tostring(properties.ipConfigurations[0].properties.subnet.id), "/")[8])
'@
        networkConnections = @'
resources | where type =~ "microsoft.network/connections"
| project id, name, resourceGroup, subscriptionId, location,
          connectionType = tostring(properties.connectionType),
          connectionStatus = tostring(properties.connectionStatus)
'@
        # AB#6928 extends the AB#7110 projection with the provider relationship scalars
        # (who carries the circuit, where, and how big) so connectivity review rules can
        # reason about the physical uplink without an ARM round trip.
        expressRouteCircuits = @'
resources | where type =~ "microsoft.network/expressroutecircuits"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name),
          circuitProvisioningState = tostring(properties.circuitProvisioningState),
          serviceProviderProvisioningState = tostring(properties.serviceProviderProvisioningState),
          serviceProviderName = tostring(properties.serviceProviderProperties.serviceProviderName),
          peeringLocation = tostring(properties.serviceProviderProperties.peeringLocation),
          bandwidthInMbps = toint(properties.serviceProviderProperties.bandwidthInMbps)
'@
        # AB#6928: classic Front Door (the type the Networking/Frontdoor.psd1 manifest targets).
        # Classic has no sku block -- the projection keeps the column (empty string) so the
        # contract shape is stable if the manifest ever moves to AFD Standard/Premium.
        frontDoors = @'
resources | where type =~ "microsoft.network/frontdoors"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name),
          provisioningState = tostring(properties.provisioningState),
          enabledState = tostring(properties.enabledState),
          endpointCount = array_length(properties.frontendEndpoints)
'@
        # AB#6928: hasPublicFrontend serialises the frontend config array and looks for the
        # publicIPAddress relationship key -- a scalar bool, no mv-expand, so a purely internal
        # LB keeps its parent row (AB#6845 class avoided by construction).
        #
        # AB#9300 phase 4: minFrontendZoneCount is the WEAKEST frontend's zone count (a rule that wants
        # "every frontend is zone-redundant" tests it > 1). The frontend array is swapped for a
        # one-element placeholder when absent/empty so mv-apply can never drop the load balancer
        # (the vanishing-parent class, AB#6845); the placeholder has no zones, so it reads 0.
        loadBalancers = @'
resources | where type =~ "microsoft.network/loadbalancers"
| extend sku = tostring(sku.name),
         tier = tostring(sku.tier),
         frontendIpCount = array_length(properties.frontendIPConfigurations),
         backendPoolCount = array_length(properties.backendAddressPools),
         hasPublicFrontend = tostring(properties.frontendIPConfigurations) contains "publicIPAddress",
         probeCount = array_length(properties.probes),
         ruleCount = array_length(properties.loadBalancingRules),
         outboundRuleCount = array_length(properties.outboundRules)
// mv-expand + summarize, not mv-apply (Resource Graph rejects mv-apply; live-verified AB#9300).
| extend frontendArr = iff(coalesce(toint(array_length(properties.frontendIPConfigurations)), 0) > 0, properties.frontendIPConfigurations, dynamic([{}]))
| mv-expand frontend = frontendArr
| summarize minFrontendZoneCount = min(coalesce(toint(array_length(frontend.zones)), 0))
    by id, name, resourceGroup, subscriptionId, location, sku, tier, frontendIpCount, backendPoolCount,
       hasPublicFrontend, probeCount, ruleCount, outboundRuleCount
| project id, name, resourceGroup, subscriptionId, location, sku, tier, frontendIpCount, backendPoolCount,
          hasPublicFrontend, probeCount, ruleCount, outboundRuleCount, minFrontendZoneCount
'@
        natGateways = @'
resources | where type =~ "microsoft.network/natgateways"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name),
          idleTimeoutInMinutes = toint(properties.idleTimeoutInMinutes),
          publicIpCount = array_length(properties.publicIpAddresses),
          subnetCount = array_length(properties.subnets)
'@
        networkInterfaces = @'
resources | where type =~ "microsoft.network/networkinterfaces"
| project id, name, resourceGroup, subscriptionId, location,
          nsgAttached = isnotempty(tostring(properties.networkSecurityGroup.id)),
          privateIpCount = array_length(properties.ipConfigurations)
'@
        networkWatchers = @'
resources | where type =~ "microsoft.network/networkwatchers"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState)
'@
        publicDnsZones = @'
resources | where type =~ "microsoft.network/dnszones"
| project id, name, resourceGroup, subscriptionId, location,
          zoneType = tostring(properties.zoneType),
          recordSetCount = toint(properties.numberOfRecordSets)
'@
        # AB#6928: per-route detail joined back onto the parent row. ARG mv-expand has no
        # kind=outer, so the expanded/summarised side is leftouter-joined onto a plain parent
        # projection -- a route table with zero routes keeps its row (routes = ""), the
        # AB#6845 vanishing-parent class. `defaultRouteNextHopType` surfaces any 0.0.0.0/0
        # route's next hop as a scalar so forced tunnelling is detectable without parsing.
        routeTables = @'
resources
| where type =~ "microsoft.network/routetables"
| project id, name, resourceGroup, subscriptionId, location,
          routeCount = array_length(properties.routes),
          subnetCount = array_length(properties.subnets),
          disableBgpRoutePropagation = tobool(properties.disableBgpRoutePropagation)
| join kind=leftouter (
    resources
    | where type =~ "microsoft.network/routetables"
    | mv-expand r = properties.routes
    | extend routeStr = strcat(tostring(r.name), ":", tostring(r.properties.addressPrefix), "->", tostring(r.properties.nextHopType))
    | extend defHop = iff(tostring(r.properties.addressPrefix) == "0.0.0.0/0", tostring(r.properties.nextHopType), "")
    | summarize routes = strcat_array(make_list(routeStr), "; "), defaultRouteNextHopType = max(defHop) by id
  ) on id
| project id, name, resourceGroup, subscriptionId, location, routeCount, subnetCount,
          disableBgpRoutePropagation, routes = coalesce(routes, ""),
          defaultRouteNextHopType = coalesce(defaultRouteNextHopType, "")
'@
        # AB#6928: monitorStatus is the profile-level probe verdict; endpointCount stays a
        # scalar count of the endpoints child array.
        # AB#9300 (depth wiring): dnsTtl is the profile's DNS time-to-live in seconds (null when absent), and
        # alwaysServeEndpointCount is how many of its endpoints have AlwaysServe enabled -- which turns
        # health probing off for that endpoint. Counted from the lower-cased endpoint list text so no per-
        # endpoint expansion is needed (and no parent row can be dropped); only the count leaves the query.
        trafficManagerProfiles = @'
resources | where type =~ "microsoft.network/trafficmanagerprofiles"
| project id, name, resourceGroup, subscriptionId, location,
          profileStatus = tostring(properties.profileStatus),
          trafficRoutingMethod = tostring(properties.trafficRoutingMethod),
          monitorStatus = tostring(properties.monitorConfig.profileMonitorStatus),
          endpointCount = array_length(properties.endpoints),
          dnsTtl = toint(properties.dnsConfig.ttl),
          alwaysServeEndpointCount = countof(tolower(tostring(properties.endpoints)), '"alwaysserve":"enabled"')
'@
        virtualWans = @'
resources | where type =~ "microsoft.network/virtualwans"
| project id, name, resourceGroup, subscriptionId, location,
          wanType = tostring(properties.type),
          allowBranchToBranchTraffic = tobool(properties.allowBranchToBranchTraffic)
'@
        # ---- AB#6928 (Epic AB#7099) -- connectivity RELATIONSHIP detail. ----
        # Per-peering pairs. mv-expand drops VNets with zero peerings, which is safe HERE
        # only because the sibling `virtualNetworks` key keeps the parent-level peeringCount
        # (the parent-preservation rule); scalar projections only per AB#5083.
        vnetPeerings = @'
resources
| where type =~ "microsoft.network/virtualnetworks"
| mv-expand p = properties.virtualNetworkPeerings
| extend remoteVnetId = tostring(p.properties.remoteVirtualNetwork.id)
| project vnet = name, resourceGroup, subscriptionId, remoteVnetId,
          remoteVnetName = tostring(split(remoteVnetId, "/")[8]),
          peeringState = tostring(p.properties.peeringState),
          allowGatewayTransit = tobool(p.properties.allowGatewayTransit),
          useRemoteGateways = tobool(p.properties.useRemoteGateways)
'@
        # Gateway connections with both relationship endpoints named. sharedKeyPresent is a
        # BOOL ONLY -- the pre-shared key VALUE is never projected (hard rule: no secrets in
        # any collected payload). localNetworkGateway2 is the embedded LNG sub-resource on
        # the connection, so its address space rides along without a join.
        vpnConnections = @'
resources
| where type =~ "microsoft.network/connections"
| extend gatewayId = tostring(properties.virtualNetworkGateway1.id)
| extend lngId = tostring(properties.localNetworkGateway2.id)
| project name, resourceGroup, subscriptionId,
          gatewayName = tostring(split(gatewayId, "/")[8]),
          connectionType = tostring(properties.connectionType),
          connectionStatus = tostring(properties.connectionStatus),
          localNetworkGatewayName = tostring(split(lngId, "/")[8]),
          localAddressPrefixes = coalesce(strcat_array(properties.localNetworkGateway2.properties.localNetworkAddressSpace.addressPrefixes, ","), ""),
          sharedKeyPresent = isnotempty(properties.sharedKey)
'@
        localNetworkGateways = @'
resources
| where type =~ "microsoft.network/localnetworkgateways"
| project name, resourceGroup, subscriptionId,
          gatewayIpAddress = tostring(properties.gatewayIpAddress),
          addressPrefixes = coalesce(strcat_array(properties.localNetworkAddressSpace.addressPrefixes, ","), "")
'@
        # Hub-per-WAN membership -- the vWAN relationship the flat virtualWans row cannot carry.
        virtualHubs = @'
resources
| where type =~ "microsoft.network/virtualhubs"
| extend wanId = tostring(properties.virtualWan.id)
// AB#9300 (depth wiring): hasExpressRouteGateway / hasVpnGateway say whether the hub carries each gateway
// (the gateways' ids are not projected); routingPreference is hubRoutingPreference. expressRouteBackedUp is
// true when the hub has BOTH gateways and prefers ExpressRoute over VPN (an unset preference is
// ExpressRoute, the platform default) -- the Well-Architected "VPN backs up ExpressRoute" shape.
| extend hasExpressRouteGateway = isnotempty(tostring(properties.expressRouteGateway.id))
| extend hasVpnGateway = isnotempty(tostring(properties.vpnGateway.id))
| extend routingPreference = tostring(properties.hubRoutingPreference)
| project name, resourceGroup, subscriptionId,
          addressPrefix = tostring(properties.addressPrefix),
          virtualWanName = tostring(split(wanId, "/")[8]),
          hasExpressRouteGateway, hasVpnGateway, routingPreference,
          expressRouteBackedUp = hasExpressRouteGateway and hasVpnGateway and routingPreference in~ ("ExpressRoute", "")
'@
        # ---- AB#7091 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Networking coverage-gap
        # close-out. Every type below is confirmed against the ARM template reference as an
        # ordinary, non-preview resource type; Route Server (product-catalogue entry, no distinct
        # ARM type -- see docs/reference/service-coverage-gap.md) and Azure Enclave (preview-only,
        # no SLA per Microsoft Learn) are deliberately NOT queried here.
        cdnProfiles = @'
resources | where type =~ "microsoft.cdn/profiles"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name),
          provisioningState = tostring(properties.provisioningState),
          frontDoorId = tostring(properties.frontDoorId)
'@
        # AB#7091: Azure Virtual Network Manager -- the fleet-wide connectivity/security-admin
        # manager, distinct from any individual VNet/NSG it governs.
        networkManagers = @'
resources | where type =~ "microsoft.network/networkmanagers"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          scopeSubscriptionCount = array_length(properties.networkManagerScopes.subscriptions),
          scopeAccesses = coalesce(strcat_array(properties.networkManagerScopeAccesses, ","), "")
'@
        # AB#7091: Firewall Manager's policy object -- distinct from the `azureFirewalls` instance
        # it attaches to (a policy can be shared across many firewalls/vHubs).
        # AB#9300 (depth wiring): the three Premium protections the Well-Architected guide asks of a policy.
        # idpsEnabled is intrusion detection in Alert or Deny mode; tlsInspectionEnabled is whether a
        # certificate authority is configured (a bool only -- neither its name nor its Key Vault secret id is
        # projected); dnsProxyEnabled is the DNS proxy switch. hasBasePolicy marks a child policy: the
        # firewall's effective IDPS mode is the stricter of child and parent, so a child's own settings
        # say nothing about what is enforced and the rule leaves it to its parent.
        firewallPolicies = @'
resources | where type =~ "microsoft.network/firewallpolicies"
| extend idpsEnabled = tostring(properties.intrusionDetection.mode) in~ ("Alert", "Deny")
| extend tlsInspectionEnabled = isnotempty(tostring(properties.transportSecurity.certificateAuthority.keyVaultSecretId))
| extend dnsProxyEnabled = coalesce(tobool(properties.dnsSettings.enableProxy), false)
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(properties.sku.tier),
          provisioningState = tostring(properties.provisioningState),
          threatIntelMode = tostring(properties.threatIntelMode),
          ruleCollectionGroupCount = array_length(properties.ruleCollectionGroups),
          idpsEnabled, tlsInspectionEnabled, dnsProxyEnabled,
          hasBasePolicy = isnotempty(tostring(properties.basePolicy.id)),
          idpsTlsDnsEnabled = idpsEnabled and tlsInspectionEnabled and dnsProxyEnabled
'@
        # AB#7091 (folds in AB#7071 -- zero collector anywhere for this type): Azure Network
        # Function Manager's deployed network-function instance (telco/hybrid NF orchestration).
        networkFunctions = @'
resources | where type =~ "microsoft.hybridnetwork/networkfunctions"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          vendorProvisioningState = tostring(properties.vendorProvisioningState),
          serviceKey = tostring(properties.serviceKey)
'@
        # ---- AB#9300 phase 4 -- ordinary ARG-indexed Networking types that had no dataset at all.
        # publicIPAddresses: every public IP, not just the orphaned ones `costCleanup.orphanedPips`
        # keeps. `attached` is true when the address is bound to an IP configuration (NIC, load
        # balancer frontend, firewall, gateway); an address bound only to a NAT gateway carries
        # properties.natGateway instead and reads attached = false here.
        publicIPAddresses = @'
resources | where type =~ "microsoft.network/publicipaddresses"
| project id, name, resourceGroup, location,
          skuName = tostring(sku.name),
          skuTier = tostring(sku.tier),
          zoneCount = array_length(zones),
          ddosProtectionMode = tostring(properties.ddosSettings.protectionMode),
          allocationMethod = tostring(properties.publicIPAllocationMethod),
          attached = isnotempty(tostring(properties.ipConfiguration.id))
'@
        # Flow logs are child resources of a Network Watcher. targetResourceId is lower-cased so a
        # rule can join it to an NSG/VNet id without caring about ARM's mixed casing. Neither the
        # storage account nor the Log Analytics workspace the log writes to is projected -- only
        # whether the log is on, how long it keeps data, and whether Traffic Analytics is enabled.
        flowLogs = @'
resources | where type =~ "microsoft.network/networkwatchers/flowlogs"
| project id,
          enabled = tobool(properties.enabled),
          targetResourceId = tolower(tostring(properties.targetResourceId)),
          retentionEnabled = tobool(properties.retentionPolicy.enabled),
          retentionDays = toint(properties.retentionPolicy.days),
          trafficAnalytics = tobool(properties.flowAnalyticsConfiguration.networkWatcherFlowAnalyticsConfiguration.enabled)
'@
        virtualMachines = @'
resources
| where type =~ "microsoft.compute/virtualmachines"
| extend zoneCount = array_length(zones)
| extend zoneRedundant = iff(zoneCount > 0, true, false)
// Region-level AZ availability (documented, stable list) — a coarse but honest
// zone-eligibility signal. SKU-level zone capability needs a join against the
// resourceSkus table, deliberately deferred: it varies per region/SKU/quota
// and would need periodic refresh to stay accurate (AB#5086).
| extend zoneEligible = location in (
    "eastus","eastus2","westus2","westus3","centralus","southcentralus",
    "northeurope","westeurope","uksouth","francecentral","germanywestcentral",
    "switzerlandnorth","norwayeast","swedencentral","southeastasia","eastasia",
    "australiaeast","japaneast","koreacentral","centralindia","canadacentral",
    "brazilsouth","uaenorth","southafricanorth"
  )
// `id` is projected for the cross-resource joins (AB#6835): "which VMs have no backup"
// correlates this id against a backup protected item's sourceResourceId.
// licenseType is how Azure Hybrid Benefit is expressed on a VM, and it is ABSENT from the
// payload unless AHB is actually configured -- so an empty string here is the finding, not
// missing data. Projected alongside osType because the benefit only applies to Windows
// Server and to RHEL/SLES BYOS: without osType a rule cannot tell "eligible but not
// claimed" (real money) from "Linux, never eligible" (noise). The legacy Excel inventory
// path already surfaced this (manifests/collectors/Compute/VirtualMachine.psd1's "Hybrid
// Benefit" column) but the assess pipeline reads collect.json, which never carried it --
// which is why finops.review.yaml correctly reported it as uncollected. (AB#6928 follow-up)
// patchMode/assessmentMode (AB#7109, Story AB#7059, Feature AB#7069, Epic AB#7099) -- the
// machine's own Update Manager ORCHESTRATION setting (who triggers assessment/install:
// AutomaticByPlatform/AutomaticByOS/Manual/ImageDefault), documented on
// properties.osProfile.{windows,linux}Configuration.patchSettings. Neither sub-object is ever
// present on the OTHER OS family, so reading whichever one is non-empty is the correct merge --
// not an ambiguity, since a VM is Windows XOR Linux.
| extend winPatchMode = tostring(properties.osProfile.windowsConfiguration.patchSettings.patchMode)
| extend linPatchMode = tostring(properties.osProfile.linuxConfiguration.patchSettings.patchMode)
| extend winAssessMode = tostring(properties.osProfile.windowsConfiguration.patchSettings.assessmentMode)
| extend linAssessMode = tostring(properties.osProfile.linuxConfiguration.patchSettings.assessmentMode)
| extend patchMode = iff(isnotempty(winPatchMode), winPatchMode, linPatchMode)
| extend assessmentMode = iff(isnotempty(winAssessMode), winAssessMode, linAssessMode)
// AB#9300 phase 4 (resilience / security posture). unmanagedOsDisk is a BOOL ONLY: an unmanaged
// disk's vhd.uri names the backing storage account and is never projected.
| project id, name, resourceGroup, subscriptionId, location, zoneRedundant, zoneEligible,
          size = tostring(properties.hardwareProfile.vmSize),
          licenseType = tostring(properties.licenseType),
          osType = tostring(properties.storageProfile.osDisk.osType),
          patchMode, assessmentMode,
          inAvailabilitySet = isnotempty(tostring(properties.availabilitySet.id)),
          unmanagedOsDisk = isnotempty(tostring(properties.storageProfile.osDisk.vhd.uri)),
          osDiskType = tostring(properties.storageProfile.osDisk.managedDisk.storageAccountType),
          securityType = tostring(properties.securityProfile.securityType),
          encryptionAtHost = tobool(properties.securityProfile.encryptionAtHost),
          bootDiagnostics = tobool(properties.diagnosticsProfile.bootDiagnostics.enabled),
          identityType = tostring(identity.type)
'@
        # AB#9300 phase 4: Virtual Machine Scale Sets had no dataset. orchestrationMode is Flexible/
        # Uniform; zoneBalance only applies to a multi-zone scale set; encryptionAtHost is read off
        # the VM profile the scale set stamps onto every instance.
        virtualMachineScaleSets = @'
resources | where type =~ "microsoft.compute/virtualmachinescalesets"
| project id, name, resourceGroup, location,
          zoneCount = array_length(zones),
          orchestrationMode = tostring(properties.orchestrationMode),
          automaticRepairs = tobool(properties.automaticRepairsPolicy.enabled),
          upgradeMode = tostring(properties.upgradePolicy.mode),
          zoneBalance = tobool(properties.zoneBalance),
          capacity = toint(sku.capacity),
          encryptionAtHost = tobool(properties.virtualMachineProfile.securityProfile.encryptionAtHost)
'@
        orphanedDisks = @'
resources | where type =~ "microsoft.compute/disks" and properties.diskState =~ "Unattached"
| project name, resourceGroup, location, sku = tostring(sku.name), sizeGb = toint(properties.diskSizeGB)
'@
        orphanedPips = @'
resources | where type =~ "microsoft.network/publicipaddresses" and isnull(properties.ipConfiguration)
| project name, resourceGroup, location, sku = tostring(sku.name)
'@
        # Diagnostic settings are not in any Resource Graph table, so this query cannot measure
        # coverage: it used to test `properties.diagnosticSettings`, which no resource has, and
        # reported 0% for every type. It now returns no rows; the inventory path measures coverage
        # from the ResourceDiagnosticSettings ARM sweep instead (see ConvertFrom-ScoutInventory).
        diagnosticCoverage = @'
resources
| where type =~ "azurescout/diagnostic-coverage-not-in-resource-graph"
| summarize total = count(), withDiag = toint(0) by type
| extend coveragePct = todouble(0)
| project type, total, withDiag, coveragePct
'@
        deployments = @'
resourcecontainers
| where type =~ "microsoft.resources/subscriptions/resourcegroups"
| project name, subscriptionId
'@
        # ---- Management plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) --------
        # Four ordinary ARG-indexed Management types the Management(10) coverage-doc table listed
        # as "not wired". CustomRoleDefinitions/PolicyComplianceStates/PolicyDefinitions/
        # PolicySetDefinitions (synthetic AZSC/* types) and MaintenanceConfigurations (already in
        # flight on a separate branch) and RecoveryVault (already wired, see the file header) are
        # deliberately not re-declared here.
        advisorScores = @'
advisorresources | where type =~ "microsoft.advisor/advisorscore"
| extend lastRefreshedScore = todouble(properties.lastRefreshedScore.score)
| project id, name, subscriptionId, lastRefreshedScore
'@
        automationAccounts = @'
resources | where type =~ "microsoft.automation/automationaccounts"
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(properties.sku.name)
'@
        recoveryVaultBackupPolicies = @'
recoveryservicesresources | where type =~ "microsoft.recoveryservices/vaults/backuppolicies"
| extend backupManagementType = tostring(properties.backupManagementType)
| extend scheduleFrequency = tostring(properties.schedulePolicy.scheduleRunFrequency)
| project id, name, resourceGroup, subscriptionId, backupManagementType, scheduleFrequency
'@
        # Lighthouse delegations live in managedservicesresources, not resources: the query
        # against resources always came back empty (live 2026-11-24: 38 delegations missed).
        lighthouseDelegations = @'
managedservicesresources | where type =~ "microsoft.managedservices/registrationdefinitions"
| extend provisioningState = tostring(properties.provisioningState)
| extend authorizationCount = array_length(properties.authorizations)
| project id, name, subscriptionId, provisioningState, authorizationCount
'@
        # ---- Management and governance coverage (AB#7085, Story AB#7071, Feature AB#7069,
        # Epic AB#7099) -- 4 ordinary ARG-indexed types the service-coverage-gap doc listed as
        # real gaps: Automanage configuration profiles, Managed Applications, Resource Mover move
        # collections, Defender EASM workspaces. Managed Grafana is NOT re-declared here -- AB#7084
        # already collects it (query pack key `managedGrafana` above, tagged 'DevOps','Management').
        # See each collector's manifest under manifests/collectors/Management/ for why the
        # remaining gaps (Blueprints -- retiring Jan 2027, Site Recovery replication items /
        # Update Management Center schedules -- nested per-parent REST enumerations, SRE Agent --
        # preview, no public ARM surface) were not forced into this pass.
        automanageConfigurationProfiles = @'
resources | where type =~ "microsoft.automanage/configurationprofiles"
| project id, name, resourceGroup, subscriptionId, location
'@
        managedApplications = @'
resources | where type =~ "microsoft.solutions/applications"
| extend managedResourceGroupId = tostring(properties.managedResourceGroupId)
| extend applicationDefinitionId = tostring(properties.applicationDefinitionId)
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, kind, managedBy = tostring(managedBy),
          managedResourceGroupId, applicationDefinitionId, provisioningState
'@
        resourceMoverCollections = @'
resources | where type =~ "microsoft.migrate/movecollections"
| extend sourceRegion = tostring(properties.sourceRegion)
| extend targetRegion = tostring(properties.targetRegion)
| extend moveType = tostring(properties.moveType)
| project id, name, resourceGroup, subscriptionId, location, sourceRegion, targetRegion, moveType
'@
        defenderEasmWorkspaces = @'
resources | where type =~ "microsoft.easm/workspaces"
| extend dataPlaneEndpoint = tostring(properties.dataPlaneEndpoint)
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, dataPlaneEndpoint, provisioningState
'@
        storageAccounts = @'
resources | where type =~ "microsoft.storage/storageaccounts"
| extend publicAccess = tobool(properties.allowBlobPublicAccess)
| extend httpsOnly = tobool(properties.supportsHttpsTrafficOnly)
| extend minTls = tostring(properties.minimumTlsVersion)
// properties.networkAcls is on the storage account resource itself (not a
// sub-resource), so it's safe to project directly — CAF-STO-05 (AB#5057).
| extend networkDefaultDeny = tostring(properties.networkAcls.defaultAction) =~ "Deny"
// AB#9300 phase 4 (authentication / encryption / exposure). `kind` is a reserved Kusto keyword,
// so it is read and written through the ['kind'] indexer.
| project id, name, resourceGroup, location, ['kind'] = tostring(['kind']), sku = tostring(sku.name),
          publicAccess, httpsOnly, minTls, networkDefaultDeny,
          sharedKeyAccess = tobool(properties.allowSharedKeyAccess),
          keySource = tostring(properties.encryption.keySource),
          infrastructureEncryption = tobool(properties.encryption.requireInfrastructureEncryption),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          allowCrossTenantReplication = tobool(properties.allowCrossTenantReplication),
          defaultToOAuth = tobool(properties.defaultToOAuthAuthentication)
'@
        # ---- Storage plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) -----------
        # Five ordinary ARG-indexed Storage-adjacent types the Storage(8) coverage-doc table listed
        # as "not wired" (the other three -- BlobContainers/FileShares/LifecyclePolicies -- are
        # synthetic ARM-child sweeps, out of scope for this flat-ARG plumbing slice).
        edgeHardwareCenterOrders = @'
resources | union edgeorderresources
| where type in~ ("microsoft.edgeorder/orders", "microsoft.edgeorder/orderitems", "microsoft.edgeorder/addresses")
| extend orderStatus = tostring(properties.orderItemDetails.orderItemStatus.status)
| project id, name, type, resourceGroup, subscriptionId, orderStatus
'@
        elasticSanVolumeGroups = @'
resources
| where type in~ ("microsoft.elasticsan/elasticsans", "microsoft.elasticsan/elasticsans/volumegroups")
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, type, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), provisioningState
'@
        netAppVolumes = @'
resources | where type =~ "microsoft.netapp/netappaccounts/capacitypools/volumes"
| extend provisioningState = tostring(properties.provisioningState)
| extend usageThresholdGB = round(properties.usageThreshold / 1073741824.0, 2)
| project id, name, resourceGroup, subscriptionId, location, provisioningState, usageThresholdGB
'@
        partnerStorageResources = @'
resources
| where type in~ ("purestorage.block/storagepools", "purestorage.block/reservations", "qumulo.storage/filesystems")
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, type, resourceGroup, subscriptionId, location, provisioningState
'@
        storageSyncServices = @'
resources
| where type in~ ("microsoft.storagesync/storagesyncservices", "microsoft.storagesync/storagesyncservices/syncgroups",
                  "microsoft.storagesync/storagesyncservices/registeredservers")
| extend incomingTrafficPolicy = tostring(properties.incomingTrafficPolicy)
| project id, name, type, resourceGroup, subscriptionId, location, incomingTrafficPolicy
'@
        # ---- Storage coverage-gap close-out (AB#7087, Story AB#7059, Feature AB#7069, Epic
        # AB#7099). Five ARG-indexed types the Storage coverage-gap doc listed as "not collected"
        # with zero collector anywhere. Queue Storage (the sixth "not collected" service) has no
        # ARG table of its own -- see Get-ScoutArmChildResource.ps1's 'StorageQueues' dataset.
        managedLustreFilesystems = @'
resources | where type =~ "microsoft.storagecache/amlfilesystems"
| extend provisioningState = tostring(properties.provisioningState)
| extend storageCapacityTiB = todouble(properties.storageCapacityTiB)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          provisioningState, storageCapacityTiB
'@
        # NOTE: Azure Data Share is cross-listed under Analytics (docs/reference/
        # service-coverage-gap.md) and is already collected+wired there as 'dataShareAccounts'
        # (see the AB#7082 Analytics coverage-gap block above) -- no separate Storage query.
        storageTasks = @'
resources | where type =~ "microsoft.storageactions/storagetasks"
| extend enabled = tobool(properties.storageTaskProperties.enabled)
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, enabled, provisioningState
'@
        storageDiscoveryWorkspaces = @'
resources | where type =~ "microsoft.storagediscovery/storagediscoveryworkspaces"
| extend sku = tostring(properties.sku)
| extend workspaceRootCount = array_length(properties.workspaceRoots)
| project id, name, resourceGroup, subscriptionId, location, sku, workspaceRootCount
'@
        storageMovers = @'
resources
| where type in~ ("microsoft.storagemover/storagemovers", "microsoft.storagemover/storagemovers/agents",
                  "microsoft.storagemover/storagemovers/endpoints", "microsoft.storagemover/storagemovers/projects")
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, type, resourceGroup, subscriptionId, location, provisioningState
'@
        sqlDatabases = @'
resources | where type =~ "microsoft.sql/servers/databases"
| extend zoneRedundant = tobool(properties.zoneRedundant)
// AB#9300 phase 4: id/location, and the backup-redundancy / replica fields a resilience rule needs.
| project id, name, resourceGroup, location, zoneRedundant, tier = tostring(sku.tier),
          backupRedundancy = tostring(properties.requestedBackupStorageRedundancy),
          secondaryType = tostring(properties.secondaryType),
          haReplicaCount = toint(properties.highAvailabilityReplicaCount)
'@
        sqlServers = @'
resources | where type =~ "microsoft.sql/servers"
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
// AB#9300 phase 4. entraOnlyAuth is the one boolean read from properties.administrators; the
// administrator's sid / tenantId / login are never projected. cmkEnabled is a bool only (the key
// uri itself is not).
| project id, name, resourceGroup, location, publicNetworkAccess,
          minimalTlsVersion = tostring(properties.minimalTlsVersion),
          entraOnlyAuth = tobool(properties.administrators.azureADOnlyAuthentication),
          identityType = tostring(identity.type),
          cmkEnabled = isnotempty(tostring(properties.keyId))
'@
        # AB#5068: Microsoft.Security/pricings ("SqlServers" plan) is the subscription-scoped
        # Defender for SQL / Advanced Threat Protection toggle and IS indexed by Resource
        # Graph — under the SecurityResources table, not the default Resources table
        # (confirmed via the ARG supported-tables-and-resource-types reference). This is a
        # coarse, subscription-wide signal (same tradeoff as security.defenderPlans /
        # CAF-SEC-02), not a per-server property — Microsoft.Sql/servers/auditingSettings and
        # .../extendedAuditingSettings (the "auditing" half of the old combined rule) are NOT
        # in that reference list; they are read per server by the SqlServerAuditing ARM child
        # sweep instead (domains.databases.sqlServerAuditing, which CAF-DB-07 scores, AB#9300).
        sqlDefenderPricing = @'
SecurityResources
| where type =~ "microsoft.security/pricings" and name =~ "sqlservers"
| project subscriptionId, name, pricingTier = tostring(properties.pricingTier)
'@
        # ---- Databases plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) ---------
        # Ten ordinary ARG-indexed database/cache PaaS types the Databases(10) coverage-doc table
        # listed as "not wired" -- manifests already collect them (Excel worksheets), this only
        # wires the scalar/count projection into the assessment payload, same pattern as every
        # other typed query in this file.
        cosmosDbAccounts = @'
resources | where type =~ "microsoft.documentdb/databaseaccounts"
| extend accountKind = tostring(['kind'])
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| extend disableLocalAuth = tobool(properties.disableLocalAuth)
// AB#9300 phase 4 (regions / zones / failover / network / CMK). zoneRedundantRegionCount counts
// the locations whose isZoneRedundant flag is true (a location with no flag counts as not
// redundant). The locations array is swapped for a one-element placeholder when absent/empty so
// mv-apply can never drop the account row (AB#6845). ipRuleCount is a COUNT -- the IP ranges
// themselves, and keyVaultKeyUri, are never projected.
| extend regionCount = array_length(properties.locations),
         automaticFailover = tobool(properties.enableAutomaticFailover),
         backupType = tostring(properties.backupPolicy.type),
         multiRegionWrites = tobool(properties.enableMultipleWriteLocations),
         minimalTlsVersion = tostring(properties.minimalTlsVersion),
         vnetFilterEnabled = tobool(properties.isVirtualNetworkFilterEnabled),
         ipRuleCount = array_length(properties.ipRules),
         cmkEnabled = isnotempty(tostring(properties.keyVaultKeyUri))
// mv-expand + summarize, not mv-apply (Resource Graph rejects mv-apply; live-verified AB#9300).
| extend locationArr = iff(coalesce(toint(array_length(properties.locations)), 0) > 0, properties.locations, dynamic([{}]))
| mv-expand loc = locationArr
| summarize zoneRedundantRegionCount = countif(coalesce(tobool(loc.isZoneRedundant), false))
    by id, name, resourceGroup, subscriptionId, location, accountKind, publicNetworkAccess, disableLocalAuth,
       regionCount, automaticFailover, backupType, multiRegionWrites, minimalTlsVersion, vnetFilterEnabled,
       ipRuleCount, cmkEnabled
| project id, name, resourceGroup, subscriptionId, location, ['kind'] = accountKind,
          publicNetworkAccess, disableLocalAuth,
          regionCount, zoneRedundantRegionCount, automaticFailover, backupType, multiRegionWrites,
          minimalTlsVersion, vnetFilterEnabled, ipRuleCount, cmkEnabled
'@
        mariaDbServers = @'
resources | where type =~ "microsoft.dbformariadb/servers"
| extend sslEnforcement = tostring(properties.sslEnforcement)
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          sslEnforcement, publicNetworkAccess
'@
        mySqlServers = @'
resources | where type =~ "microsoft.dbformysql/servers"
| extend sslEnforcement = tostring(properties.sslEnforcement)
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          sslEnforcement, publicNetworkAccess
'@
        # AB#9300 phase 4 (HA / backup / encryption). highAvailability.mode is Disabled / SameZone /
        # ZoneRedundant; geoRedundantBackup, storage.autoGrow and the authConfig switches are
        # Enabled/Disabled enums, kept as strings.
        mySqlFlexibleServers = @'
resources | where type =~ "microsoft.dbformysql/flexibleservers"
| extend version = tostring(properties.version)
| extend publicNetworkAccess = tostring(properties.network.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          version, publicNetworkAccess,
          haMode = tostring(properties.highAvailability.mode),
          geoBackup = tostring(properties.backup.geoRedundantBackup),
          backupRetentionDays = toint(properties.backup.backupRetentionDays),
          encryptionType = tostring(properties.dataEncryption.type),
          storageAutoGrow = tostring(properties.storage.autoGrow)
'@
        postgreSqlFlexibleServers = @'
resources | where type =~ "microsoft.dbforpostgresql/flexibleservers"
| extend version = tostring(properties.version)
| extend publicNetworkAccess = tostring(properties.network.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          version, publicNetworkAccess,
          tier = tostring(sku.tier),
          haMode = tostring(properties.highAvailability.mode),
          geoBackup = tostring(properties.backup.geoRedundantBackup),
          backupRetentionDays = toint(properties.backup.backupRetentionDays),
          encryptionType = tostring(properties.dataEncryption.type),
          entraAuth = tostring(properties.authConfig.activeDirectoryAuth),
          passwordAuth = tostring(properties.authConfig.passwordAuth),
          // AB#9300 (depth wiring): maintenanceWindow.customWindow is Enabled when the owner chose the
          // patching window, Disabled when the platform picks one (the default).
          customMaintenanceWindow = tostring(properties.maintenanceWindow.customWindow)
'@
        # AB#9300 phase 4. Classic Cache for Redis (microsoft.cache/redis) keeps its SKU under
        # properties.sku (the top-level `sku` column is ABSENT), so `sku` read from the top level was
        # always empty for it; Redis Enterprise (microsoft.cache/redisenterprise) keeps it in the
        # top-level `sku` column. skuFamily/skuCapacity exist only on the classic properties.sku.
        # NEVER read properties.redisConfiguration as a whole: it holds the rdb/aof storage
        # CONNECTION STRINGS. The single key aad-enabled is extracted by name and nothing else.
        redisCaches = @'
resources | where type in~ ("microsoft.cache/redis", "microsoft.cache/redisenterprise")
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| extend skuName = iff(type =~ "microsoft.cache/redis", tostring(properties.sku.name), tostring(sku.name))
| project id, name, type, resourceGroup, subscriptionId, location, sku = skuName,
          skuFamily = tostring(properties.sku.family),
          skuCapacity = toint(properties.sku.capacity),
          publicNetworkAccess,
          zoneCount = array_length(zones),
          zonalAllocationPolicy = tostring(properties.zonalAllocationPolicy),
          replicasPerPrimary = coalesce(toint(properties.replicasPerMaster), toint(properties.replicasPerPrimary)),
          minimumTlsVersion = tostring(properties.minimumTlsVersion),
          nonSslPortEnabled = tobool(properties.enableNonSslPort),
          // Classic caches: an absent flag is Azure's default -- access keys allowed -- so it reads
          // false, not null. Enterprise keeps null (its setting is on the database, AB#9300).
          accessKeyAuthDisabled = iff(type =~ "microsoft.cache/redis", coalesce(tobool(properties.disableAccessKeyAuthentication), false), tobool(properties.disableAccessKeyAuthentication)),
          aadEnabled = tobool(properties.redisConfiguration['aad-enabled']),
          highAvailability = tostring(properties.highAvailability)
'@
        sqlManagedInstances = @'
resources | where type =~ "microsoft.sql/managedinstances"
| extend publicDataEndpointEnabled = tobool(properties.publicDataEndpointEnabled)
| extend vCores = toint(sku.capacity)
// AB#9300 phase 4. entraOnlyAuth is the one boolean read from properties.administrators; the
// administrator's sid / tenantId / login are never projected.
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          publicDataEndpointEnabled, vCores,
          zoneRedundant = tobool(properties.zoneRedundant),
          backupRedundancy = tostring(properties.requestedBackupStorageRedundancy),
          entraOnlyAuth = tobool(properties.administrators.azureADOnlyAuthentication),
          minimalTlsVersion = tostring(properties.minimalTlsVersion),
          cmkEnabled = isnotempty(tostring(properties.keyId))
'@
        sqlManagedInstanceDatabases = @'
resources | where type =~ "microsoft.sql/managedinstances/databases"
| extend status = tostring(properties.status)
| project id, name, resourceGroup, subscriptionId, status
'@
        sqlElasticPools = @'
resources | where type =~ "microsoft.sql/servers/elasticpools"
| project id, name, resourceGroup, subscriptionId, location,
          skuName = tostring(sku.name), skuTier = tostring(sku.tier)
'@
        sqlVirtualMachines = @'
resources | where type =~ "microsoft.sqlvirtualmachine/sqlvirtualmachines"
| extend sqlImageSku = tostring(properties.sqlImageSku)
| extend sqlServerLicenseType = tostring(properties.sqlServerLicenseType)
| project id, name, resourceGroup, subscriptionId, location, sqlImageSku, sqlServerLicenseType
'@
        # ---- Databases coverage gap (AB#7090, Story AB#7071/AB#7059, Feature AB#7069, Epic
        # AB#7099). Two ordinary ARG-indexed types the Databases(15-published/10-collected)
        # coverage-doc row listed as "Not collected", both zero-collector-anywhere gaps so this
        # also folds in AB#7071. Resource type strings confirmed against the ARM template
        # reference on Microsoft Learn (learn.microsoft.com/azure/templates/microsoft.documentdb).
        # Azure DocumentDB is the 2025 rebrand of the vCore-based MongoDB service -- a distinct
        # resource provider from the RU-based Cosmos DB collected above (`mongoClusters`, not
        # `databaseAccounts`).
        documentDbMongoClusters = @'
resources | where type =~ "microsoft.documentdb/mongoclusters"
| extend provisioningState = tostring(properties.provisioningState)
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(properties.compute.tier), provisioningState, publicNetworkAccess
'@
        # Azure Managed Instance for Apache Cassandra -- `Microsoft.DocumentDB/cassandraClusters`,
        # GA since the 2024-11-15 API version, distinct from both Cosmos DB and DocumentDB above.
        managedCassandraClusters = @'
resources | where type =~ "microsoft.documentdb/cassandraclusters"
| extend provisioningState = tostring(properties.provisioningState)
| extend cassandraVersion = tostring(properties.cassandraVersion)
| extend authenticationMethod = tostring(properties.authenticationMethod)
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState, cassandraVersion, authenticationMethod
'@
        webApps = @'
resources | where type =~ "microsoft.web/sites"
| extend httpsOnly = tobool(properties.httpsOnly)
| extend minTls = tostring(properties.siteConfig.minTlsVersion)
// virtualNetworkSubnetId and hostNameSslStates are top-level site properties
// (NOT part of the siteConfig summary object, which Resource Graph does not
// fully expand) — CAF-WEB-04/05 (AB#5057). customDomainBound is a coarse
// signal (more than the always-present *.azurewebsites.net entry), same
// tradeoff as the VM zoneEligible heuristic below.
| extend vnetIntegrated = isnotempty(tostring(properties.virtualNetworkSubnetId))
| extend customDomainBound = array_length(properties.hostNameSslStates) > 1
// AB#9300 phase 4: id/location/kind (app vs function app vs Linux, from the ['kind'] indexer --
// `kind` is a reserved Kusto keyword), exposure and identity.
| project id, name, resourceGroup, location, ['kind'] = tostring(['kind']), httpsOnly, minTls,
          vnetIntegrated, customDomainBound,
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          identityType = tostring(identity.type),
          clientCertEnabled = tobool(properties.clientCertEnabled)
'@
        # ---- Web plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) ---------------
        # Twelve ordinary ARG-indexed Web/App-Service-adjacent types the Web(12) coverage-doc table
        # listed as "not wired" -- same plumbing fix as the Databases block above.
        appServiceCertificates = @'
resources
| where type in~ ("microsoft.certificateregistration/certificateorders", "microsoft.web/certificates")
| extend keyVaultId = tostring(properties.keyVaultId)
| project id, name, type, resourceGroup, subscriptionId, location, keyVaultId
'@
        appServiceDomains = @'
resources | where type =~ "microsoft.domainregistration/domains"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, provisioningState
'@
        appServiceEnvironments = @'
resources | where type =~ "microsoft.web/hostingenvironments"
| extend status = tostring(properties.status)
| extend aseKind = tostring(['kind'])
| project id, name, resourceGroup, subscriptionId, location, status, ['kind'] = aseKind
'@
        appServicePlans = @'
resources | where type =~ "microsoft.web/serverfarms"
| extend reserved = tobool(properties.reserved)
// AB#9300 phase 4: zone redundancy and instance count (the plan's sku.capacity) / tier.
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name), reserved,
          zoneRedundant = tobool(properties.zoneRedundant),
          instanceCount = toint(sku.capacity),
          tier = tostring(sku.tier)
'@
        communicationServices = @'
resources
| where type in~ ("microsoft.communication/communicationservices", "microsoft.communication/emailservices",
                  "microsoft.communication/emailservices/domains")
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, type, resourceGroup, subscriptionId, location, provisioningState
'@
        webAppDeploymentSlots = @'
resources | where type =~ "microsoft.web/sites/slots"
| extend state = tostring(properties.state)
| extend siteName = tostring(split(id, "/slots/")[0])
| project id, name, siteName, resourceGroup, subscriptionId, state
'@
        fluidRelayServers = @'
resources | where type =~ "microsoft.fluidrelay/fluidrelayservers"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, provisioningState
'@
        notificationHubNamespaces = @'
resources
| where type in~ ("microsoft.notificationhubs/namespaces", "microsoft.notificationhubs/namespaces/notificationhubs")
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, type, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), provisioningState
'@
        signalRServices = @'
resources | where type =~ "microsoft.signalrservice/signalr"
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          publicNetworkAccess
'@
        springApps = @'
resources | where type in~ ("microsoft.appplatform/spring", "microsoft.appplatform/spring/apps")
| extend zoneRedundant = tobool(properties.zoneRedundant)
| project id, name, type, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          zoneRedundant
'@
        staticWebApps = @'
resources | where type =~ "microsoft.web/staticsites"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          provisioningState
'@
        webPubSubServices = @'
resources | where type =~ "microsoft.signalrservice/webpubsub"
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          publicNetworkAccess
'@
        aksClusters = @'
resources | where type =~ "microsoft.containerservice/managedclusters"
| extend k8sVersion = tostring(properties.kubernetesVersion)
| extend privateCluster = tobool(properties.apiServerAccessProfile.enablePrivateCluster)
| extend rbacEnabled = tobool(properties.enableRBAC)
| extend networkPolicyEnabled = isnotempty(tostring(properties.networkProfile.networkPolicy))
| extend aadIntegrated = isnotnull(properties.aadProfile)
// AB#9300 phase 4: cluster-level scalars, carried through the summarize by listing them in its
// `by` clause. authorizedIpRangeCount is a COUNT -- the ranges themselves are never projected.
| extend tier = tostring(sku.tier)
| extend disableLocalAccounts = tobool(properties.disableLocalAccounts)
| extend upgradeChannel = tostring(properties.autoUpgradeProfile.upgradeChannel)
| extend nodeOsUpgradeChannel = tostring(properties.autoUpgradeProfile.nodeOSUpgradeChannel)
| extend authorizedIpRangeCount = array_length(properties.apiServerAccessProfile.authorizedIPRanges)
| extend defenderEnabled = tobool(properties.securityProfile.defender.securityMonitoring.enabled)
| extend workloadIdentity = tobool(properties.securityProfile.workloadIdentity.enabled)
| extend azureRbac = tobool(properties.aadProfile.enableAzureRBAC)
// AB#9300 (depth wiring): the Azure Policy add-on (addonProfiles.azurepolicy.enabled) is what enforces
// pod and cluster standards -- deployment safeguards need it too. A bool only.
| extend azurePolicyAddon = tobool(properties.addonProfiles.azurepolicy.enabled)
// agentPoolProfiles is an array, so per-pool zone spread needs mv-expand +
// summarize back to one row per cluster — CAF-CON-05 (AB#5057).
// systemPoolMinNodes is the smallest node count a SYSTEM pool is allowed to fall to: minCount
// when the pool autoscales, otherwise its fixed count. A pool with no autoscale flag is treated
// as fixed-size. min() ignores nulls, so a cluster with no system pool reads null.
| mv-expand pool = properties.agentPoolProfiles
| extend poolZoned = array_length(pool.availabilityZones) > 0
| extend poolAutoscale = coalesce(tobool(pool.enableAutoScaling), false)
| extend isSystemPool = tostring(pool.mode) =~ "System"
// `count` is a reserved word in Kusto: pool.count is a parse error, pool['count'] is not
// (live-verified AB#9300). minif ignores non-system pools, so no system pool reads null.
| extend poolMinNodes = iff(poolAutoscale, toint(pool.minCount), toint(pool['count']))
| summarize totalPools = count(), zonedPools = countif(poolZoned), autoscalePools = countif(poolAutoscale),
            systemPoolMinNodes = minif(poolMinNodes, isSystemPool)
    by id, name, resourceGroup, location, k8sVersion, privateCluster, rbacEnabled, networkPolicyEnabled, aadIntegrated,
       tier, disableLocalAccounts, upgradeChannel, nodeOsUpgradeChannel, authorizedIpRangeCount,
       defenderEnabled, workloadIdentity, azureRbac, azurePolicyAddon
| extend allPoolsZoned = zonedPools == totalPools
| extend allPoolsAutoscale = autoscalePools == totalPools
| project id, name, resourceGroup, location, k8sVersion, privateCluster, rbacEnabled, networkPolicyEnabled, aadIntegrated,
          allPoolsZoned, tier, systemPoolMinNodes, allPoolsAutoscale, disableLocalAccounts, upgradeChannel,
          nodeOsUpgradeChannel, authorizedIpRangeCount, defenderEnabled, workloadIdentity, azureRbac,
          azurePolicyAddon
'@
        containerRegistries = @'
resources | where type =~ "microsoft.containerregistry/registries"
| extend adminEnabled = tobool(properties.adminUserEnabled)
| extend publicAccess = tostring(properties.publicNetworkAccess)
// AB#9300 (depth wiring): id and subscriptionId, so a rule can join a registry to its subscription's
// Defender for Containers plan.
| project id, subscriptionId, name, resourceGroup, sku = tostring(sku.name), adminEnabled, publicAccess
'@
        # ---- AB#7110 -- Containers(4) coverage gap. Ordinary ARG-indexed ARM types, same
        # verification standard as the rest of this file.
        openShiftClusters = @'
resources | where type =~ "microsoft.redhatopenshift/openshiftclusters"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState)
'@
        # AB#9300 phase 4. configuration.secrets is NEVER projected (it holds secret values); only
        # the ingress exposure switches and the scale floor are.
        # AB#9300 (depth wiring): containerCount and containersWithoutAllProbes say whether every
        # container carries a liveness, a readiness AND a startup probe (the Well-Architected guide asks
        # for all three). Only the probe TYPE is read -- never a probe's host, path or headers. The
        # container list is expanded and summarised back to one row per app (Resource Graph has no
        # mv-apply); an absent/empty list is swapped for a one-element placeholder so the app row is
        # never dropped (AB#6845), and the placeholder is not counted as a container.
        containerApps = @'
resources | where type =~ "microsoft.app/containerapps"
| extend provisioningState = tostring(properties.provisioningState)
| extend environmentId = tostring(properties.environmentId)
| extend minReplicas = toint(properties.template.scale.minReplicas)
| extend externalIngress = tobool(properties.configuration.ingress.external)
| extend allowInsecure = tobool(properties.configuration.ingress.allowInsecure)
| extend identityType = tostring(identity.type)
| extend containerCount = array_length(properties.template.containers)

| extend containerArr = iff(coalesce(toint(array_length(properties.template.containers)), 0) > 0, properties.template.containers, dynamic([{}]))
| mv-expand ctr = containerArr
| extend probeTypes = tostring(ctr.probes)
| extend isRealContainer = tostring(ctr) != "{}"
| extend hasAllProbes = probeTypes contains '"type":"Liveness"' and probeTypes contains '"type":"Readiness"' and probeTypes contains '"type":"Startup"'
| summarize containersWithoutAllProbes = countif(isRealContainer and not(hasAllProbes))
    by id, name, resourceGroup, subscriptionId, location, provisioningState, environmentId, minReplicas,
       externalIngress, allowInsecure, identityType, containerCount
| project id, name, resourceGroup, subscriptionId, location, provisioningState, environmentId, minReplicas,
          externalIngress, allowInsecure, identityType, containerCount, containersWithoutAllProbes
'@
        # AB#9300 phase 4. properties.appLogsConfiguration.logAnalyticsConfiguration.sharedKey is NEVER
        # projected. ['internal'] is bracket-quoted so the alias can never collide with a keyword.
        # AB#9300 (depth wiring): logDestination is appLogsConfiguration.destination (log-analytics,
        # azure-monitor or none) and logsExported is true when the environment sends its console and
        # system logs anywhere -- either of those two destinations, or an OpenTelemetry logs destination.
        # Only the destination NAME is read; the workspace id and shared key never are, and neither is the
        # OpenTelemetry destinations' configuration (it carries partner API keys).
        containerAppEnvironments = @'
resources | where type =~ "microsoft.app/managedenvironments"
| extend logDestination = tostring(properties.appLogsConfiguration.destination)
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          zoneRedundant = tobool(properties.zoneRedundant),
          ['internal'] = tobool(properties.vnetConfiguration.internal),
          vnetIntegrated = isnotempty(tostring(properties.vnetConfiguration.infrastructureSubnetId)),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          logDestination,
          logsExported = logDestination in~ ("log-analytics", "azure-monitor")
                         or coalesce(toint(array_length(properties.openTelemetryConfiguration.logsConfiguration.destinations)), 0) > 0
'@
        containerGroups = @'
resources | where type =~ "microsoft.containerinstance/containergroups"
| project id, name, resourceGroup, subscriptionId, location,
          osType = tostring(properties.osType), restartPolicy = tostring(properties.restartPolicy)
'@
        keyVaults = @'
resources | where type =~ "microsoft.keyvault/vaults"
| extend softDelete = tobool(properties.enableSoftDelete)
| extend purgeProtection = tobool(properties.enablePurgeProtection)
| project id, name, resourceGroup, softDelete, purgeProtection
'@
        # ---- Security plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) ----------
        # Ten ordinary ARG-indexed Security types the Security(14) coverage-doc table listed as
        # "not wired" (the other four, DefenderAlerts/Assessments/Pricing/SecureScore, resolve to
        # the synthetic AZSC/Subscription/SecurityPolicySweep type already covered by
        # security.defenderPlans -- deliberately not re-wired here, see the file header).
        # NOTE: wafPolicies/ddosProtectionPlans/applicationSecurityGroups are NOT redeclared here
        # -- AB#7063 (below) already wires all three with a fuller projection.
        appComplianceReports = @'
resources
| where type in~ ("microsoft.appcomplianceautomation/reports", "microsoft.appcomplianceautomation/reports/snapshots")
| extend triggerType = tostring(properties.triggerTime)
| project id, name, type, resourceGroup, subscriptionId, triggerType
'@
        # AB#7089 (Story AB#7071, Feature AB#7069, Epic AB#7099) -- Security coverage-gap
        # close-out: `microsoft.attestation/attestationproviders` is the one genuinely
        # uncollected, ordinary ARG-indexed type left in the Security(19-published/14-collected)
        # coverage-doc row (the doc's other "Not collected" EASM row is stale -- EASM is already
        # collected as Management/DefenderEasmWorkspaces, AB#7085).
        attestationProviders = @'
resources | where type =~ "microsoft.attestation/attestationproviders"
| extend status = tostring(properties.status)
| extend trustModel = tostring(properties.trustModel)
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, subscriptionId, location, status, trustModel,
          publicNetworkAccess
'@
        artifactSigningAccounts = @'
resources | where type =~ "microsoft.codesigning/codesigningaccounts"
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name)
'@
        cloudHsmClusters = @'
resources | where type =~ "microsoft.hardwaresecuritymodules/cloudhsmclusters"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, provisioningState
'@
        confidentialLedgers = @'
resources | where type =~ "microsoft.confidentialledger/ledgers"
| extend provisioningState = tostring(properties.provisioningState)
| extend ledgerType = tostring(properties.ledgerType)
| project id, name, resourceGroup, subscriptionId, location, provisioningState, ledgerType
'@
        entraDomainServices = @'
resources | where type =~ "microsoft.aad/domainservices"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, provisioningState
'@
        managedHsms = @'
resources | where type =~ "microsoft.keyvault/managedhsms"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          provisioningState
'@
        # Sentinel: `microsoft.securityinsights/onboardingstates` is the reliable, Sentinel-
        # specific ARM signal. Its sibling type on the manifest, `microsoft.operationsmanagement/
        # solutions`, is the SAME generic Log Analytics solutions type LAWorkspaceSolutions
        # (deferred in the AB#7064 Monitor plumbing pass) would also match -- deliberately not
        # queried here to avoid a false "Sentinel enabled" positive off an unrelated solution.
        sentinelWorkspaces = @'
resources | where type =~ "microsoft.securityinsights/onboardingstates"
| extend provisioningState = tostring(properties.provisioningState)
| project id, name, resourceGroup, subscriptionId, provisioningState
'@
        # ---- Identity plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) ----------
        # ManagedIds is the one non-Graph, ARG-indexed collector in the Identity(16) coverage-doc
        # table -- every other Identity collector declares an `entra/*` type (Microsoft Graph API,
        # not ARM/ARG), deliberately out of scope, see the file header.
        managedIdentities = @'
resources | where type =~ "microsoft.managedidentity/userassignedidentities"
| project id, name, resourceGroup, subscriptionId, location
'@
        # ---- AB#7063 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Defender-for-Cloud
        # detail collectors, Security(17) coverage gap ------------------------------------------
        # manifests/collectors/Security/*.psd1 had 17 collectors; only defenderPlans/keyVaults
        # (plus the since-removed Key Vault secret/key listings) reached the assessment payload
        # before this pass.
        #
        # Wired here -- ordinary ARG-indexed `resources` table rows, same fix pattern as
        # AB#7064/7065/7066:
        #   wafPolicies / ddosProtectionPlans / applicationSecurityGroups
        #
        # RE-WIRED as of AB#7059: DefenderAlerts.psd1, DefenderAssessments.psd1 and
        # DefenderSecureScore.psd1 all declare the synthetic `AZSC/Subscription/
        # SecurityPolicySweep` type. This comment previously said the only code that ever
        # populates that sweep is Get-ScoutDefenderPlanSweep.ps1 (pricing tiers only) -- that was
        # stale: Get-ScoutSubscriptionSecurityPolicySweep.ps1 already calls Get-AzSecurityAlert/
        # Get-AzSecurityAssessment/Get-AzSecuritySecureScore per subscription and returns all
        # three datasets, but only its PolicyComplianceStates output was ever read into the
        # canonical contract (the -IncludePolicyCompliance block below) -- the rest was collected
        # and discarded on every run. See `security.defenderAlerts`/`defenderAssessments`/
        # `defenderSecureScores` below: no new REST calls, just reading the rest of $sweepResults.
        #
        # DefenderPricing.psd1 ALSO declares that same synthetic type and reads from the same
        # `/pricings` endpoint as `security.defenderPlans`. AB#7279 reuses its already-collected
        # rows as the source for defenderPlans on combined runs, but intentionally does not add a
        # duplicate DefenderPricing canonical key. The inventory-only detail columns (Extensions,
        # Deprecated, Replaced By, Free Trial Remaining Days) remain outside the assessment
        # contract because no live rule consumes them.
        wafPolicies = @'
resources
| where type in~ (
    "microsoft.network/applicationgatewaywebapplicationfirewallpolicies",
    "microsoft.network/frontdoorwebapplicationfirewallpolicies",
    "microsoft.cdn/cdnwebapplicationfirewallpolicies")
| extend enabledStateRaw = tostring(properties.policySettings.enabledState)
| extend stateRaw = tostring(properties.policySettings.state)
| extend enabledState = iff(isnotempty(enabledStateRaw), enabledStateRaw, stateRaw)
| extend mode = tostring(properties.policySettings.mode)
| extend managedRuleSetCount = array_length(properties.managedRules.managedRuleSets)
| extend customRuleCount = iff(isnotnull(properties.customRules.rules), array_length(properties.customRules.rules), array_length(properties.customRules))
| project id, name, resourceGroup, subscriptionId, location, type,
          sku = tostring(sku.name), provisioningState = tostring(properties.provisioningState),
          enabledState, mode, managedRuleSetCount, customRuleCount
'@
        ddosProtectionPlans = @'
resources | where type =~ "microsoft.network/ddosprotectionplans"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          protectedVNetCount = array_length(properties.virtualNetworks),
          resourceGuid = tostring(properties.resourceGuid)
'@
        applicationSecurityGroups = @'
resources | where type =~ "microsoft.network/applicationsecuritygroups"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          resourceGuid = tostring(properties.resourceGuid)
'@
        # ---- cross-resource join sources (AB#6835) --------------------------------------------
        # Each of these exists to be the OTHER half of a rule, not to be scored on its own.
        #
        # THEY DO NOT COST A ROUND TRIP. Every one is also shaped by ConvertFrom-ScoutInventory
        # from rows the single raw pass already returned, so on the default (inverted) path these
        # KQL bodies are never sent. They exist for the `-UseLiveQueries` escape hatch and as the
        # executable specification the shaper is verified against -- the same arrangement as the
        # other 34 derivable queries (see the AB#5639 note at the top of this file).
        #
        # backupProtectedItems is the answer to "which VMs have no backup". A protected item's
        # properties.sourceResourceId IS the protected resource's ARM id, which is the join key.
        backupProtectedItems = @'
recoveryservicesresources
| where type =~ "microsoft.recoveryservices/vaults/backupfabrics/protectioncontainers/protecteditems"
| extend sourceResourceId = tostring(properties.sourceResourceId)
| extend protectionState = tostring(properties.protectionState)
| extend lastBackupStatus = tostring(properties.lastBackupStatus)
| extend backupManagementType = tostring(properties.backupManagementType)
| project id, name, resourceGroup, subscriptionId, sourceResourceId, protectionState,
          lastBackupStatus, backupManagementType
'@
        snapshots = @'
resources | where type =~ "microsoft.compute/snapshots"
| extend sourceDiskId = tostring(properties.creationData.sourceResourceId)
| extend sizeGb = toint(properties.diskSizeGB)
| extend created = tostring(properties.timeCreated)
| project id, name, resourceGroup, subscriptionId, sourceDiskId, sizeGb, created,
          sku = tostring(sku.name)
'@
        managedDisks = @'
resources | where type =~ "microsoft.compute/disks"
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name),
          diskState = tostring(properties.diskState), sizeGb = toint(properties.diskSizeGB),
          zoneCount = array_length(zones),
          networkAccessPolicy = tostring(properties.networkAccessPolicy),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          encryptionType = tostring(properties.encryption.type)
'@
        # ---- Migration domain (AB#6830/AB#6831/AB#6832) ---------------------------------------
        # The SMART assessment scores migration readiness and cannot run on an estate where none
        # of this was ever queried. Before this existed the Migration category had zero collectors
        # and zero assessment inputs, so a SMART score would have been manufactured from nothing.
        migrateProjects = @'
resources
| where type in~ ("microsoft.migrate/migrateprojects", "microsoft.migrate/projects", "microsoft.migrate/assessmentprojects")
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| extend projectStatus = tostring(properties.projectStatus)
| project id, name, type, resourceGroup, subscriptionId, location, publicNetworkAccess, projectStatus
'@
        migrationServices = @'
resources
| where type in~ ("microsoft.datamigration/services", "microsoft.datamigration/sqlmigrationservices",
                  "microsoft.databox/jobs", "microsoft.databoxedge/databoxedgedevices")
| project id, name, type, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState)
'@
        discoverySites = @'
resources
| where type startswith "microsoft.offazure/"
| project id, name, type, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState)
'@
        diskEncryptionSets = @'
resources | where type =~ "microsoft.compute/diskencryptionsets"
| extend keyVaultId = tostring(properties.activeKey.sourceVault.id)
| extend encryptionType = tostring(properties.encryptionType)
| extend autoKeyRotation = tobool(properties.rotationToLatestKeyVersionEnabled)
| project id, name, resourceGroup, subscriptionId, keyVaultId, encryptionType, autoKeyRotation
'@
        cognitiveAccounts = @'
resources | where type =~ "microsoft.cognitiveservices/accounts"
| extend publicAccess = tostring(properties.publicNetworkAccess)
// `kind` is a reserved Kusto keyword — it can be neither an extend target nor a
// project alias; read the built-in column via ['kind'] and expose it as accountKind.
| extend accountKind = tostring(['kind'])
// `identity` is a top-level Resource Graph column (not under properties) —
// CAF-AI-03 (AB#5057). properties.encryption.keySource is the standard
// BYOK/CMK marker used across RPs (matches EventHub/Synapse) — CAF-AI-05.
| extend identityType = tostring(identity.type)
| extend cmkEnabled = tostring(properties.encryption.keySource) =~ "Microsoft.KeyVault"
// id/location/disableLocalAuth: CAF-AI-04's percentage needs a key (it counted id, which was
// never projected, so it was always Unknown); APPP-02/05 list regions; the AI rules check local
// (key) auth is off (AB#9300).
| extend disableLocalAuth = tobool(properties.disableLocalAuth)
| project id, name, resourceGroup, location, accountKind, publicAccess, identityType, cmkEnabled, disableLocalAuth
'@
        arcServers = @'
resources | where type =~ "microsoft.hybridcompute/machines"
| extend status = tostring(properties.status)
// patchMode/assessmentMode (AB#7109) -- same PatchSettings shape Microsoft.HybridCompute
// documents for an Arc-enabled server as Microsoft.Compute does for an Azure VM; see the
// virtualMachines query above for why reading whichever OS family's sub-object is non-empty is
// the correct (not ambiguous) merge.
| extend winPatchMode = tostring(properties.osProfile.windowsConfiguration.patchSettings.patchMode)
| extend linPatchMode = tostring(properties.osProfile.linuxConfiguration.patchSettings.patchMode)
| extend winAssessMode = tostring(properties.osProfile.windowsConfiguration.patchSettings.assessmentMode)
| extend linAssessMode = tostring(properties.osProfile.linuxConfiguration.patchSettings.assessmentMode)
| extend patchMode = iff(isnotempty(winPatchMode), winPatchMode, linPatchMode)
| extend assessmentMode = iff(isnotempty(winAssessMode), winAssessMode, linAssessMode)
| project name, resourceGroup, status, agentVersion = tostring(properties.agentVersion),
          patchMode, assessmentMode
'@
        # ---- Azure Update Manager patch detail (AB#7107 AB#7108, Story AB#7059, Feature AB#7069,
        # Epic AB#7099) -- reads Update Manager's OWN Resource Graph tables, exactly as the raw
        # pass's -IncludeUpdateManagerResources sweep does (see Get-ScoutRawInventory.ps1's
        # AB#6731 comment for the full read-only rationale: this is what Update Manager already
        # recorded, never a fresh guest-OS scan). Both tables cover
        # microsoft.compute/virtualmachines, microsoft.hybridcompute/machines AND
        # microsoft.connectedvmwarevsphere/virtualmachines (Arc-enabled VMware) in one query, so
        # `platform` distinguishes which kind of machine a row is about.
        #
        # Each table also carries child `.../softwarepatches` rows (per-update KB/classification
        # detail) -- excluded here because this is the per-MACHINE summary row a rule scores
        # against, not the per-update detail a future collector could add separately.
        #
        # `id` is `<machineId>/patch{Assessment,Installation}Results/<latest-or-GUID>`
        # (documented ARM id shape) -- `machineId` below recovers the machine's own ARM id so a
        # rule can join this row back to compute.virtualMachines[].id / a future
        # hybrid.arcServers[].id, the same join pattern backupProtectedItems.sourceResourceId
        # already establishes for XR-BKP-01/02.
        patchAssessments = @'
patchassessmentresources
| where type !endswith "softwarepatches"
| extend sepIdx = indexof(tolower(id), "/patchassessmentresults/")
| extend machineId = substring(id, 0, sepIdx)
| extend platform = case(
    type startswith "microsoft.compute", "AzureVM",
    type startswith "microsoft.hybridcompute", "ArcServer",
    type startswith "microsoft.connectedvmwarevsphere", "AVS",
    "Unknown")
| project machineId, platform, subscriptionId, resourceGroup,
          osType = tostring(properties.osType),
          rebootPending = tobool(properties.rebootPending),
          patchServiceUsed = tostring(properties.patchServiceUsed),
          startDateTime = tostring(properties.startDateTime),
          lastModifiedDateTime = tostring(properties.lastModifiedDateTime),
          availablePatchCountByClassification = properties.availablePatchCountByClassification
'@
        patchInstallations = @'
patchinstallationresources
| where type !endswith "softwarepatches"
| extend sepIdx = indexof(tolower(id), "/patchinstallationresults/")
| extend machineId = substring(id, 0, sepIdx)
| extend platform = case(
    type startswith "microsoft.compute", "AzureVM",
    type startswith "microsoft.hybridcompute", "ArcServer",
    type startswith "microsoft.connectedvmwarevsphere", "AVS",
    "Unknown")
| project machineId, platform, subscriptionId, resourceGroup,
          osType = tostring(properties.osType),
          status = tostring(properties.status),
          installationActivityId = tostring(properties.installationActivityId),
          installedPatchCount = toint(properties.installedPatchCount),
          failedPatchCount = toint(properties.failedPatchCount),
          pendingPatchCount = toint(properties.pendingPatchCount),
          notSelectedPatchCount = toint(properties.notSelectedPatchCount),
          excludedPatchCount = toint(properties.excludedPatchCount),
          rebootStatus = tostring(properties.rebootStatus),
          maintenanceWindowExceeded = tobool(properties.maintenanceWindowExceeded),
          startDateTime = tostring(properties.startDateTime),
          lastModifiedDateTime = tostring(properties.lastModifiedDateTime)
'@
        eventHubNamespaces = @'
resources | where type =~ "microsoft.eventhub/namespaces"
| extend zoneRedundant = tobool(properties.zoneRedundant)
| extend publicAccess = tostring(properties.publicNetworkAccess)
// The ARM property is isAutoInflateEnabled, not autoInflateEnabled — CAF-INT-05 (AB#5057).
| extend autoInflateEnabled = tobool(properties.isAutoInflateEnabled)
// AB#9300 phase 4 (capacity / geo-replication / auth / encryption). geoReplicaCount is a COUNT of
// the geoDataReplication locations; encryption.keyVaultProperties is NEVER projected -- only the
// key source and whether infrastructure (double) encryption is required.
| project id, name, resourceGroup, location, zoneRedundant, publicAccess, autoInflateEnabled,
          skuName = tostring(sku.name),
          capacity = toint(sku.capacity),
          maxThroughputUnits = toint(properties.maximumThroughputUnits),
          geoReplicaCount = array_length(properties.geoDataReplication.locations),
          disableLocalAuth = tobool(properties.disableLocalAuth),
          minimumTlsVersion = tostring(properties.minimumTlsVersion),
          cmkKeySource = tostring(properties.encryption.keySource),
          doubleEncryption = tobool(properties.encryption.requireInfrastructureEncryption)
'@
        # AB#9300 phase 4: zoneCount is the top-level `zones` array (a Premium instance spread over
        # availability zones); additionalRegionCount is a COUNT of the extra gateway regions.
        # AB#9300 (depth wiring): legacyProtocolEnabled is true when ANY of the legacy transport protocols
        # (SSL 3.0, TLS 1.0, TLS 1.1) is explicitly on for clients or for the back ends, false when all
        # the settings that are present say off, and null when the service reports none of them (the
        # default then depends on the service's creation date, so it is not guessed).
        # legacyCipherEnabled is the Triple DES cipher switch. The values live in customProperties as the
        # strings 'True' / 'False'; only those seven named keys are read, never the bag as a whole.
        apiManagement = @'
resources | where type =~ "microsoft.apimanagement/service"
| extend virtualNetworkType = tostring(properties.virtualNetworkType)
| extend ssl30 = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Protocols.Ssl30"]))
| extend tls10 = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Protocols.Tls10"]))
| extend tls11 = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Protocols.Tls11"]))
| extend backendSsl30 = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Backend.Protocols.Ssl30"]))
| extend backendTls10 = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Backend.Protocols.Tls10"]))
| extend backendTls11 = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Backend.Protocols.Tls11"]))
| extend legacyProtocolEnabled = iff(isnull(ssl30) and isnull(tls10) and isnull(tls11) and isnull(backendSsl30) and isnull(backendTls10) and isnull(backendTls11),
                                     bool(null),
                                     coalesce(ssl30, false) or coalesce(tls10, false) or coalesce(tls11, false) or coalesce(backendSsl30, false) or coalesce(backendTls10, false) or coalesce(backendTls11, false))
| project id, name, resourceGroup, location, sku = tostring(sku.name), virtualNetworkType,
          zoneCount = array_length(zones),
          capacity = toint(sku.capacity),
          additionalRegionCount = array_length(properties.additionalLocations),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          identityType = tostring(identity.type),
          legacyProtocolEnabled,
          legacyCipherEnabled = tobool(tostring(properties.customProperties["Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Ciphers.TripleDes168"]))
'@
        serviceBusNamespaces = @'
resources | where type =~ "microsoft.servicebus/namespaces"
| extend publicAccess = tostring(properties.publicNetworkAccess)
// AB#9300 phase 4. encryption.keyVaultProperties is NEVER projected; only the key source is.
| project id, name, resourceGroup, location, publicAccess,
          tier = tostring(sku.tier),
          capacity = toint(sku.capacity),
          zoneRedundant = tobool(properties.zoneRedundant),
          geoReplicaCount = array_length(properties.geoDataReplication.locations),
          disableLocalAuth = tobool(properties.disableLocalAuth),
          minimumTlsVersion = tostring(properties.minimumTlsVersion),
          cmkKeySource = tostring(properties.encryption.keySource)
'@
        # AB#9300 phase 4: Event Grid topics, domains and namespaces had no dataset. disableLocalAuth
        # applies to topics/domains and zoneRedundant (isZoneRedundant) to namespaces, so each is
        # null on the other types. inboundIpRuleCount is a COUNT -- the IP masks are never projected.
        eventGrid = @'
resources
| where type in~ ("microsoft.eventgrid/topics", "microsoft.eventgrid/domains", "microsoft.eventgrid/namespaces")
| project id, name, type,
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          inboundIpRuleCount = array_length(properties.inboundIpRules),
          minimumTlsVersion = tostring(properties.minimumTlsVersionAllowed),
          disableLocalAuth = tobool(properties.disableLocalAuth),
          zoneRedundant = tobool(properties.isZoneRedundant),
          identityType = tostring(identity.type)
'@
        iotHubs = @'
resources | where type =~ "microsoft.devices/iothubs"
| extend publicAccess = tostring(properties.publicNetworkAccess)
// disableLocalAuth (documented IotHubProperties field) is true when SAS
// tokens issued from the hub's own shared access policies are rejected,
// forcing Microsoft Entra ID + RBAC for service-API access — CAF-IOT-06
// (AB#5075). This is a hub-level *service-API* auth control, distinct from
// per-device X.509/TPM-vs-symmetric-key credential choice (CAF-IOT-02, still
// manual — that lives in the device registry, a data-plane store Resource
// Graph does not index).
| extend disableLocalAuth = tobool(properties.disableLocalAuth)
| project id, name, resourceGroup, sku = tostring(sku.name), publicAccess, disableLocalAuth
'@
        # AB#330: Microsoft.Devices/provisioningServices (Device Provisioning Service) IS
        # indexed by Resource Graph (confirmed via the ARG supported-tables-and-resource-types
        # reference, entry 473). allocationPolicy and publicNetworkAccess are documented
        # top-level IotDpsPropertiesDescription fields. linkedHubCount is a COUNT of the
        # linked-hub array only (array_length(properties.iotHubs)) -- each entry's
        # `connectionString` is a secret and is never read or projected here. DPS enrollment
        # groups (where the per-device cert-vs-symmetric-key auth type actually lives) remain
        # a data-plane child store Resource Graph does not index -- CAF-IOT-03 stays manual.
        dpsInstances = @'
resources | where type =~ "microsoft.devices/provisioningservices"
| extend publicAccess = tostring(properties.publicNetworkAccess)
| extend allocationPolicy = tostring(properties.allocationPolicy)
| extend linkedHubCount = array_length(properties.iotHubs)
| project id, name, resourceGroup, sku = tostring(sku.name), publicAccess, allocationPolicy, linkedHubCount
'@
        # AB#330: Microsoft.DigitalTwins/digitalTwinsInstances IS indexed by Resource Graph
        # (confirmed via the ARG supported-tables-and-resource-types reference, entry 491).
        # publicNetworkAccess and privateEndpointConnections are documented top-level
        # properties on the digitalTwinsInstances resource itself (not a sub-resource join).
        # `identity` is a top-level Resource Graph column -- same pattern as
        # cognitiveAccounts.identityType (AB#5057) -- CAF-IOT-11. The message-routing
        # endpoints (Microsoft.DigitalTwins/digitalTwinsInstances/endpoints -- EventGrid/
        # EventHub/ServiceBus routes) are a distinct ARM child resource type that does NOT
        # appear in that same ARG reference, so they are not ARG-queryable and stay manual.
        digitalTwinsInstances = @'
resources | where type =~ "microsoft.digitaltwins/digitaltwinsinstances"
| extend publicAccess = tostring(properties.publicNetworkAccess)
| extend privateEndpointConnectionCount = array_length(properties.privateEndpointConnections)
| extend identityType = tostring(identity.type)
| project id, name, resourceGroup, publicAccess, privateEndpointConnectionCount, identityType
'@
        # AB#7083: Microsoft.IoTOperations/instances IS indexed by Resource Graph (confirmed
        # against manifests/azure-provider-types.json and the ARM template reference). Arc-enabled
        # Kubernetes IoT workload (2024+), deployed onto a customLocation extended location.
        # description and schemaRegistryRef are documented top-level InstanceProperties fields;
        # identity.type and extendedLocation.name/type are top-level resource columns, same
        # pattern as digitalTwinsInstances.identityType above -- no sub-resource join needed.
        iotOperationsInstances = @'
resources | where type =~ "microsoft.iotoperations/instances"
| extend schemaRegistryId = tostring(properties.schemaRegistryRef.resourceId)
| extend identityType = tostring(identity.type)
| extend extendedLocationName = tostring(extendedLocation.name)
| extend extendedLocationType = tostring(extendedLocation.type)
| project name, resourceGroup, description = tostring(properties.description),
          schemaRegistryId, identityType, extendedLocationName, extendedLocationType
'@
        synapseWorkspaces = @'
resources | where type =~ "microsoft.synapse/workspaces"
| extend publicAccess = tostring(properties.publicNetworkAccess)
// properties.managedVirtualNetwork is "default" when the workspace-managed
// VNet is on, empty otherwise — a top-level workspace property, not a
// sub-resource — CAF-ANL-03 (AB#5057).
| extend managedVnetEnabled = isnotempty(tostring(properties.managedVirtualNetwork))
| project name, resourceGroup, publicAccess, managedVnetEnabled
'@
        # AB#5071: Microsoft.Purview/accounts IS indexed by Resource Graph (confirmed via the
        # ARG supported-tables-and-resource-types reference), unlike Data Factory/Synapse
        # pipeline linked services (CAF-ANL-04, still manual — linked services are a
        # data-plane sub-object of the factory/pipeline payload, not a distinct ARM child
        # resource) or Synapse workspace firewall rules (CAF-ANL-05, still manual — not in
        # that reference list either). Existence-only signal, same coarse tradeoff as the
        # VM zoneEligible / webApps customDomainBound heuristics above: a Purview account
        # existing is evidence a governance foundation is in place, not proof the whole
        # analytics estate is catalogued/classified — CAF-ANL-02.
        purviewAccounts = @'
resources | where type =~ "microsoft.purview/accounts"
| project name, resourceGroup, subscriptionId
'@
        # ---- AB#7110 -- Analytics(3) coverage gap. Ordinary ARG-indexed ARM types, same
        # verification standard as the rest of this file.
        databricksWorkspaces = @'
resources | where type =~ "microsoft.databricks/workspaces"
// AB#9300 phase 4. vnetInjected is a BOOL ONLY (the customer VNet id itself is not projected).
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name),
          managedResourceGroupId = tostring(properties.managedResourceGroupId),
          vnetInjected = isnotempty(tostring(properties.parameters.customVirtualNetworkId.value)),
          noPublicIp = tobool(properties.parameters.enableNoPublicIp.value),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          requiredNsgRules = tostring(properties.requiredNsgRules)
'@
        dataExplorerClusters = @'
resources | where type =~ "microsoft.kusto/clusters"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), state = tostring(properties.state)
'@
        streamAnalyticsJobs = @'
resources | where type =~ "microsoft.streamanalytics/streamingjobs"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(properties.sku.name), jobState = tostring(properties.jobState)
'@
        # ---- AB#7082 -- Analytics coverage-gap closeout (Story AB#7059, Feature AB#7069, Epic
        # AB#7099). Six ordinary ARG-indexed types the docs/reference/service-coverage-gap.md
        # Analytics row listed as "Not collected" (Analysis Services, Data Factory, Data Share,
        # HDInsight, Power BI Embedded, Microsoft Fabric capacity). Same declarative-collector
        # provenance standard as the AB#7110 block above -- see
        # manifests/collectors/Analytics/{AnalysisServices,DataFactory,DataShare,HDInsight,
        # PowerBIEmbedded,FabricCapacity}.psd1.
        analysisServicesServers = @'
resources | where type =~ "microsoft.analysisservices/servers"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), provisioningState = tostring(properties.provisioningState),
          state = tostring(properties.state)
'@
        dataFactories = @'
resources | where type =~ "microsoft.datafactory/factories"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          identityType = tostring(identity.type)
'@
        dataShareAccounts = @'
resources | where type =~ "microsoft.datashare/accounts"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          identityType = tostring(identity.type)
'@
        hdInsightClusters = @'
resources | where type =~ "microsoft.hdinsight/clusters"
| project id, name, resourceGroup, subscriptionId, location,
          clusterVersion = tostring(properties.clusterVersion),
          clusterKind = tostring(properties.clusterDefinition.kind),
          clusterState = tostring(properties.clusterState),
          publicNetworkAccess = tostring(properties.networkProperties.publicNetworkAccess)
'@
        powerBIEmbeddedCapacities = @'
resources | where type =~ "microsoft.powerbidedicated/capacities"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), provisioningState = tostring(properties.provisioningState),
          mode = tostring(properties.mode)
'@
        fabricCapacities = @'
resources | where type =~ "microsoft.fabric/capacities"
| project id, name, resourceGroup, subscriptionId, location,
          sku = tostring(sku.name), state = tostring(properties.state)
'@
        arcExtensions = @'
resources | where type =~ "microsoft.hybridcompute/machines/extensions"
| extend extensionType = tostring(properties.type)
| extend machineId = tostring(split(id, "/extensions/")[0])
| project machineId, name, extensionType, resourceGroup
'@
        azureLocalClusters = @'
resources | where type =~ "microsoft.azurestackhci/clusters"
// connectivityStatus is the documented cluster-resource health enum
// (Connected/Disconnected/NotConnectedRecently/PartiallyConnected/
// NotYetRegistered/NotSpecified) — CAF-HYB-05 (AB#5057).
// nodeCount/clusterVersion added for AB#6803 (WAF-AZLOCAL-RE-02/RE-03/OE-06) — same
// agent-reported properties the pre-retirement Hybrid/Clusters collector already read.
| extend connectivityStatus = tostring(properties.connectivityStatus)
// nodeCount — WAF-AVD-RE-01 (AB#6819) / WAF-AZLOCAL-RE-02 (AB#6803). clusterNodes is the
// field the pre-retirement Hybrid/Clusters collector and ConvertFrom-ScoutInventory.ps1 both
// read (properties.reportedProperties.clusterNodes); a cluster that has not yet reported
// (nodes absent) yields $null, not 0 — treated as "not yet known", not "single node".
| extend nodeCount = array_length(properties.reportedProperties.clusterNodes)
| extend clusterVersion = tostring(properties.reportedProperties.clusterVersion)
// softwareAssuranceStatus (AB#7093, WAF-AZLOCAL-CO-03/CO-04) — Software Assurance is the
// licensing vehicle Azure Local's Azure Hybrid Benefit rides on; properties.softwareAssuranceProperties
// is the documented ARM shape (learn.microsoft.com/azure/templates/microsoft.azurestackhci/clusters),
// enum 'Enabled'/'Disabled'. A cluster that has never set an intent reports $null, not 'Disabled' --
// treated as "not yet configured", the same not-yet-known convention nodeCount/clusterVersion above use.
| extend softwareAssuranceStatus = tostring(properties.softwareAssuranceProperties.softwareAssuranceStatus)
| project name, resourceGroup, subscriptionId, connectivityStatus, nodeCount, clusterVersion, softwareAssuranceStatus
'@
        # AB#6803 (WAF-AZLOCAL-RE-03/OE-03) — confirmed ARG-indexed
        # (microsoft.azurestackhci/logicalnetworks, learn.microsoft.com/azure/governance/
        # resource-graph/reference/supported-tables-resources). First-subnet fields match the
        # existing Hybrid/LogicalNetworks declarative collector's "primary subnet" convention.
        logicalNetworks = @'
resources | where type =~ "microsoft.azurestackhci/logicalnetworks"
| extend subnetCount = array_length(properties.subnets)
| extend firstSubnet = properties.subnets[0]
| extend vmSwitchName = tostring(properties.vmSwitchName)
| extend addressPrefix = tostring(firstSubnet.properties.addressPrefix)
| extend vlan = toint(firstSubnet.properties.vlan)
| project name, resourceGroup, subscriptionId, vmSwitchName, subnetCount, addressPrefix, vlan
'@
        # AB#7061 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Azure Local child resources.
        # `manifests/collectors/Hybrid/*.psd1` for each of the nine types below already exist and
        # are confirmed ARG-indexed (ordinary `resources`-table rows -- verified against the Azure
        # Resource Graph supported-tables-and-resource-types reference before being added, same
        # standard as every other query in this file); this only wires their query into the
        # assessment payload the way AB#7064/7065/7066 wired the last three plumbing slices.
        # VirtualMachines/ArcSites are deliberately NOT re-declared here -- they are already wired,
        # via the ARM-child sweep (azureLocalVirtualMachineInstances/arcSites above), because
        # Resource Graph does not index their synthetic types. ArcServerOperationalData is also
        # not re-declared -- its ResourceTypes is `microsoft.hybridcompute/machines`, the same type
        # arcServers already queries above; its distinguishing operational fields (patch
        # assessment, backup status) come from a separate per-machine REST envelope this collect
        # pass does not make, so only the base machine row (already covered by arcServers) is
        # in scope here.
        # customLocations (AB#7059) -- microsoft.extendedlocation/customlocations is the ARM
        # projection an Azure Local cluster's Arc Resource Bridge registers so AKS/Arc-enabled
        # workloads can target the cluster; ordinary ARG-indexed type, same fix pattern as the
        # other AB#7061 Azure Local child resources below.
        customLocations = @'
resources
| where type =~ "microsoft.extendedlocation/customlocations"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          hostResourceId = tostring(properties.hostResourceId),
          hostType = tostring(properties.hostType),
          namespace = tostring(properties.namespace)
'@
        arcDataControllers = @'
resources
| where type =~ "microsoft.azurearcdata/datacontrollers"
| project id, name, resourceGroup, subscriptionId, location,
          infrastructure = tostring(properties.infrastructure),
          k8sNamespace = tostring(properties.k8sRaw.metadata.namespace),
          provisioningState = tostring(properties.provisioningState)
'@
        arcGateways = @'
resources
| where type =~ "microsoft.hybridcompute/gateways"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          gatewayType = tostring(properties.gatewayType),
          gatewayEndpoint = tostring(properties.gatewayEndpoint)
'@
        arcKubernetes = @'
resources
| where type =~ "microsoft.kubernetes/connectedclusters"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          connectivityStatus = tostring(properties.connectivityStatus),
          distribution = tostring(properties.distribution),
          kubernetesVersion = tostring(properties.kubernetesVersion),
          totalNodeCount = toint(properties.totalNodeCount)
'@
        arcResourceBridge = @'
resources
| where type =~ "microsoft.resourceconnector/appliances"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          status = tostring(properties.status),
          distro = tostring(properties.distro),
          version = tostring(properties.version),
          infrastructureProvider = tostring(properties.infrastructureConfig.provider)
'@
        arcSqlManagedInstances = @'
resources
| where type =~ "microsoft.azurearcdata/sqlmanagedinstances"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          dataControllerId = tostring(properties.dataControllerId),
          tier = tostring(properties.tier),
          vCoresRequest = toint(properties.vCores['request']),
          vCoresLimit = toint(properties.vCores['limit'])
'@
        arcSqlServers = @'
resources
| where type =~ "microsoft.azurearcdata/sqlserverinstances"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          version = tostring(properties.version),
          edition = tostring(properties.edition),
          licenseType = tostring(properties.licenseType),
          vCore = toint(properties.vCore),
          patchLevel = tostring(properties.patchLevel),
          azureDefenderStatus = tostring(properties.azureDefenderStatus)
'@
        galleryImages = @'
resources
| where type =~ "microsoft.azurestackhci/galleryimages"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          osType = tostring(properties.osType),
          hyperVGeneration = tostring(properties.hyperVGeneration),
          publisher = tostring(properties.identifier.publisher),
          offer = tostring(properties.identifier.offer),
          sku = tostring(properties.identifier.sku),
          imageVersion = tostring(properties.version.name)
'@
        marketplaceGalleryImages = @'
resources
| where type =~ "microsoft.azurestackhci/marketplacegalleryimages"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          status = tostring(properties.status.provisioningStatus.status),
          osType = tostring(properties.osType),
          hyperVGeneration = tostring(properties.hyperVGeneration),
          publisher = tostring(properties.identifier.publisher),
          offer = tostring(properties.identifier.offer),
          sku = tostring(properties.identifier.sku),
          imageVersion = tostring(properties.version.name)
'@
        storageContainers = @'
resources
| where type =~ "microsoft.azurestackhci/storagecontainers"
| project id, name, resourceGroup, subscriptionId, location,
          provisioningState = tostring(properties.provisioningState),
          status = tostring(properties.status.provisioningStatus.status),
          path = tostring(properties.path),
          availableSizeGB = round(properties.status.availableSizeBytes / 1073741824.0, 2),
          containerSizeGB = round(properties.status.containerSizeBytes / 1073741824.0, 2)
'@
        logAnalyticsWorkspaces = @'
resources | where type =~ "microsoft.operationalinsights/workspaces"
| extend retentionInDays = toint(properties.retentionInDays)
// AB#9300 phase 4. A workspace's pricing tier lives in properties.sku.name (the top-level `sku`
// column is not where it is carried). dailyQuotaGb is -1 when no cap is set.
| project id, name, resourceGroup, location, retentionInDays,
          skuName = tostring(properties.sku.name),
          dailyQuotaGb = todouble(properties.workspaceCapping.dailyQuotaGb),
          publicNetworkAccessForIngestion = tostring(properties.publicNetworkAccessForIngestion),
          publicNetworkAccessForQuery = tostring(properties.publicNetworkAccessForQuery),
          disableLocalAuth = tobool(properties.features.disableLocalAuth),
          resourceContextAccess = tobool(properties.features.enableLogAccessUsingOnlyResourcePermissions),
          replicationEnabled = tobool(properties.replication.enabled)
'@
        # ---- Azure Update Manager (AB#7065, Story AB#7065, Feature AB#7069, Epic AB#7099) -------
        # microsoft.maintenance/maintenanceconfigurations IS Resource Graph indexed (confirmed
        # against the ARG supported-tables-and-resource-types reference, same verification
        # standard as every other query in this file) -- the manifest
        # manifests/collectors/Management/MaintenanceConfigurations.psd1 already renders it as an
        # Excel worksheet, but nothing projected it into the scalar assessment shape until now.
        # Every field below mirrors a column that manifest already reads off the Az cmdlet
        # equivalent (maintenanceScope, maintenanceWindow.recurEvery/startDateTime/duration/
        # timeZone, installPatches.rebootSetting) -- documented MaintenanceConfiguration ARM
        # properties, kept as scalars so a rule never needs `.length`/array tricks (AB#5083).
        maintenanceConfigurations = @'
resources | where type =~ "microsoft.maintenance/maintenanceconfigurations"
| extend scope = tostring(properties.maintenanceScope)
| extend recurEvery = tostring(properties.maintenanceWindow.recurEvery)
| extend startDateTime = tostring(properties.maintenanceWindow.startDateTime)
| extend duration = tostring(properties.maintenanceWindow.duration)
| extend timeZone = tostring(properties.maintenanceWindow.timeZone)
| extend rebootSetting = tostring(properties.installPatches.rebootSetting)
| project name, resourceGroup, subscriptionId, scope, recurEvery, startDateTime, duration,
          timeZone, rebootSetting
'@
        # ---- AI workload domain additions (AB#6818) --------------------------------------------
        # `cognitiveAccounts` above already carries accountKind, so OpenAI/Applied-AI PaaS
        # presence is read from it directly (no new query needed for that half). What is missing
        # is the custom-build side of WAF-AI-APPD-06/APPP-03's PaaS-vs-custom comparison and the
        # grounding-pipeline existence check WAF-AI-GROUND-02 -- both need resource types
        # `cognitiveAccounts` does not cover.
        mlWorkspaces = @'
resources | where type =~ "microsoft.machinelearningservices/workspaces"
| extend workspaceKind = tostring(['kind'])
| extend publicAccess = tostring(properties.publicNetworkAccess)
| extend identityType = tostring(identity.type)
| extend isolationMode = tostring(properties.managedNetwork.isolationMode)
// AB#9300 phase 4: customer-managed-key status and the two workspace-mode flags.
| project id, name, resourceGroup, location, workspaceKind, publicAccess, identityType, isolationMode,
          cmkStatus = tostring(properties.encryption.status),
          hbiWorkspace = tobool(properties.hbiWorkspace),
          v1LegacyMode = tobool(properties.v1LegacyMode)
'@
        searchServices = @'
resources | where type =~ "microsoft.search/searchservices"
| extend publicAccess = tostring(properties.publicNetworkAccess)
| extend disableLocalAuth = tobool(properties.disableLocalAuth)
| extend replicaCount = toint(properties.replicaCount)
// AB#9300 phase 4. ipRuleCount is a COUNT -- the IP rules themselves are never projected.
| project id, name, resourceGroup, location, sku = tostring(sku.name), publicAccess, disableLocalAuth, replicaCount,
          identityType = tostring(identity.type),
          cmkEnforcement = tostring(properties.encryptionWithCmk.enforcement),
          ipRuleCount = array_length(properties.networkRuleSet.ipRules),
          semanticSearch = tostring(properties.semanticSearch),
          partitionCount = toint(properties.partitionCount)
'@
        # ---- AI + Machine Learning coverage-gap close-out (AB#7086, folds in AB#7071) ----------
        # All three resource types below are confirmed ARG-indexed via the ARM template reference
        # on Microsoft Learn (learn.microsoft.com/azure/templates/<provider>/<type>).
        videoIndexerAccounts = @'
resources | where type =~ "microsoft.videoindexer/accounts"
| extend publicAccess = tostring(properties.publicNetworkAccess)
| extend identityType = tostring(identity.type)
| extend privateEndpointConnectionCount = array_length(properties.privateEndpointConnections)
| extend openAiLinked = isnotempty(tostring(properties.openAiServices.resourceId))
| project name, resourceGroup, publicAccess, identityType, privateEndpointConnectionCount, openAiLinked
'@
        healthBots = @'
resources | where type =~ "microsoft.healthbot/healthbots"
| extend skuName = tostring(sku.name)
| extend identityType = tostring(identity.type)
| project name, resourceGroup, skuName, identityType
'@
        planetaryComputerGeoCatalogs = @'
resources | where type =~ "microsoft.orbital/geocatalogs"
| extend tier = tostring(properties.tier)
| extend identityType = tostring(identity.type)
| project name, resourceGroup, tier, identityType
'@
        # ---- AVD (on Azure Local) workload domain additions (AB#6819) --------------------------
        # microsoft.desktopvirtualization/* and microsoft.azurestackhci/logicalnetworks are both
        # confirmed ARG-indexed resource types (Azure Resource Graph supported-tables-and-
        # resource-types reference) — same verification standard as every other query in this
        # file. Scout already renders these as Excel inventory collectors
        # (manifests/collectors/Compute/AVD*.psd1); this is the first time they are also
        # projected into the scalar `domains`/`compute` shape the rule engine reads.
        avdHostPools = @'
resources | where type =~ "microsoft.desktopvirtualization/hostpools"
| extend hostPoolType = tostring(properties.hostPoolType)
| extend loadBalancerType = tostring(properties.loadBalancerType)
| extend maxSessionLimit = toint(properties.maxSessionLimit)
// General-AVD workload review (WAF-AVDAZ, AB#9300). registrationInfo.token is never projected.
| extend startVMOnConnect = tobool(properties.startVMOnConnect)
| extend validationEnvironment = tobool(properties.validationEnvironment)
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| extend agentUpdateType = tostring(properties.agentUpdate.type)
| extend preferredAppGroupType = tostring(properties.preferredAppGroupType)
| project id, name, resourceGroup, location, hostPoolType, loadBalancerType, maxSessionLimit,
    startVMOnConnect, validationEnvironment, publicNetworkAccess, agentUpdateType, preferredAppGroupType
'@
        # Session hosts, advisor scores, backup policies and Edge orders live outside the resources
        # table (Resource Graph table reference); querying resources always returned nothing.
        avdSessionHosts = @'
desktopvirtualizationresources | where type =~ "microsoft.desktopvirtualization/hostpools/sessionhosts"
| extend hostPoolName = tostring(split(id, "/sessionHosts/")[0])
| extend status = tostring(properties.status)
| extend agentVersion = tostring(properties.agentVersion)
// resourceId (the session host's VM) is the key the WAF-AVDAZ rules join virtualMachines on.
| extend resourceId = tostring(properties.resourceId)
| extend updateState = tostring(properties.updateState)
| project name, hostPoolName, status, agentVersion, resourceId, updateState
'@
        avdScalingPlans = @'
resources | where type =~ "microsoft.desktopvirtualization/scalingplans"
| extend hostPoolRefCount = array_length(properties.hostPoolReferences)
// The host pools this plan actually scales (scalingPlanEnabled), lower-cased for the join.
// mv-expand + summarize, not mv-apply (Resource Graph rejects mv-apply; live-verified AB#9300).
| extend refArr = iff(coalesce(toint(array_length(properties.hostPoolReferences)), 0) > 0, properties.hostPoolReferences, dynamic([{}]))
| mv-expand hostPoolReference = refArr
| extend enabledHostPoolId = iff(coalesce(tobool(hostPoolReference.scalingPlanEnabled), false), tolower(tostring(hostPoolReference.hostPoolArmPath)), "")
| summarize enabledHostPools = make_set_if(bag_pack("id", enabledHostPoolId), isnotempty(enabledHostPoolId))
    by name, resourceGroup, hostPoolRefCount
| project name, resourceGroup, hostPoolRefCount, enabledHostPools
'@
        avdWorkspaces = @'
resources | where type =~ "microsoft.desktopvirtualization/workspaces"
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| project id, name, resourceGroup, location, publicNetworkAccess
'@
        # NOTE: logicalNetworks (microsoft.azurestackhci/logicalnetworks) is declared once,
        # above, under the AB#6803 Azure Local block — that projection is a superset (adds
        # vmSwitchName/subnetCount/addressPrefix/vlan) of what AB#6819's AVD-on-Azure-Local
        # assessment needs, so it is reused rather than re-declared here.
        # ---- Azure VMware Solution (AB#6820, Epic AB#6454) -------------------------------------
        # Microsoft.AVS/privateClouds IS Resource Graph indexed (it is what the existing
        # Compute/VMWare.psd1 inventory collector already queries) -- unlike almost everything
        # else the WAF-AVS-* enumeration cites, the private-cloud resource itself is a normal ARM
        # resource, not vCenter/NSX-T/vSAN-internal state. Every field below is a documented
        # top-level property on the AVS PrivateCloud resource (verified against the
        # Microsoft.AVS/privateClouds ARM template reference before being added):
        #   availability.strategy / availability.zone  -- WAF-AVS-RE-04 (zonal/stretched-cluster)
        #   managementCluster.clusterSize               -- WAF-AVS-RE-05 (minimum host count)
        #   circuit.expressRouteID                       -- AVS-C5 (hub/vWAN connectivity)
        #   encryption.status                            -- WAF-AVS-SEC-05 (encryption enabled)
        #   internet                                     -- AVS-C3 (internet egress toggle)
        #   identitySources / externalCloudLinks          -- array counts only, no credential material
        # AB#9300, 3.18.19 -- the private cloud's own extended properties (the API versions through
        # 2025-09-01 carry all of them), each a scalar, a count or a boolean:
        #   availability.secondaryZone / secondaryCircuit -- the second zone and circuit of a stretched cloud
        #   provisioningState                              -- Succeeded / Updating / Failed ...
        #   dnsZoneType                                    -- Public or Private (Gen 2)
        #   extendedNetworkBlocks                          -- a COUNT of the extra address blocks, never the CIDRs
        #   nsxPublicIpQuotaRaised                         -- Enabled / Disabled
        #   virtualNetworkId                               -- a BOOLEAN: set on a Gen 2 cloud deployed in a VNet
        #   identity.type                                  -- None / SystemAssigned
        #   encryption.keyVaultProperties.keyState / versionType -- the customer-managed key's health; the
        #                                                     key name, version and vault URL are NOT projected
        # NEVER projected: vcenterPassword, nsxtPassword, the identity sources' password and username,
        # vcfLicense (the licence key), the vCenter / NSX certificate thumbprints, the endpoint
        # addresses, the networkBlock and the management, provisioning and vMotion networks.
        privateClouds = @'
resources | where type =~ "microsoft.avs/privateclouds"
| extend availabilityStrategy = tostring(properties.availability.strategy)
| extend availabilityZone = tostring(properties.availability.zone)
| extend availabilitySecondaryZone = tostring(properties.availability.secondaryZone)
| extend clusterSize = toint(properties.managementCluster.clusterSize)
| extend expressRouteCircuitId = tostring(properties.circuit.expressRouteID)
| extend secondaryCircuitPresent = isnotempty(tostring(properties.secondaryCircuit.expressRouteID))
| extend encryptionStatus = tostring(properties.encryption.status)
| extend encryptionKeyState = tostring(properties.encryption.keyVaultProperties.keyState)
| extend encryptionKeyVersionType = tostring(properties.encryption.keyVaultProperties.versionType)
| extend internet = tostring(properties.internet)
| extend identitySourceCount = array_length(properties.identitySources)
| extend externalCloudLinkCount = array_length(properties.externalCloudLinks)
| extend provisioningState = tostring(properties.provisioningState)
| extend dnsZoneType = tostring(properties.dnsZoneType)
| extend extendedNetworkBlockCount = array_length(properties.extendedNetworkBlocks)
| extend nsxPublicIpQuotaRaised = tostring(properties.nsxPublicIpQuotaRaised)
| extend virtualNetworkIdSet = isnotempty(tostring(properties.virtualNetworkId))
| extend identityType = tostring(identity.type)
| project id, name, resourceGroup, subscriptionId, sku = tostring(sku.name),
          availabilityStrategy, availabilityZone, availabilitySecondaryZone, clusterSize,
          expressRouteCircuitId, secondaryCircuitPresent, encryptionStatus, encryptionKeyState,
          encryptionKeyVersionType, internet, identitySourceCount, externalCloudLinkCount,
          provisioningState, dnsZoneType, extendedNetworkBlockCount, nsxPublicIpQuotaRaised,
          virtualNetworkIdSet, identityType
'@
        # ---- Compute coverage-gap close-out (AB#7088, folds in AB#7071) -------------------------
        # All five types are confirmed ARG-indexed against manifests/azure-provider-types.json --
        # Microsoft.Nutanix/nodes additionally confirmed via the Azure Resource Graph
        # supported-tables-and-resource-types reference on Microsoft Learn (Nutanix Cloud Clusters
        # on Azure has no dedicated cluster resource; the tenant-visible ARM surface is the node).
        computeFleets = @'
resources | where type =~ "microsoft.azurefleet/fleets"
| extend identityType = tostring(identity.type)
| extend regularPriorityAllocationStrategy = tostring(properties.regularPriorityProfile.allocationStrategy)
| extend spotPriorityAllocationStrategy = tostring(properties.spotPriorityProfile.allocationStrategy)
| project name, resourceGroup, identityType, regularPriorityAllocationStrategy, spotPriorityAllocationStrategy
'@
        batchAccounts = @'
resources | where type =~ "microsoft.batch/batchaccounts"
| extend poolAllocationMode = tostring(properties.poolAllocationMode)
| extend publicNetworkAccess = tostring(properties.publicNetworkAccess)
| extend identityType = tostring(identity.type)
| extend encryptionKeySource = tostring(properties.encryption.keySource)
| project name, resourceGroup, poolAllocationMode, publicNetworkAccess, identityType, encryptionKeySource
'@
        dedicatedHostGroups = @'
resources | where type =~ "microsoft.compute/hostgroups"
| extend platformFaultDomainCount = toint(properties.platformFaultDomainCount)
| extend supportAutomaticPlacement = tobool(properties.supportAutomaticPlacement)
| extend ultraSsdEnabled = tobool(properties.additionalCapabilities.ultraSSDEnabled)
| project name, resourceGroup, platformFaultDomainCount, supportAutomaticPlacement, ultraSsdEnabled
'@
        vmImageTemplates = @'
resources | where type =~ "microsoft.virtualmachineimages/imagetemplates"
| extend sourceType = tostring(properties.source.type)
| extend buildTimeoutMinutes = toint(properties.buildTimeoutInMinutes)
| extend identityType = tostring(identity.type)
| project name, resourceGroup, sourceType, buildTimeoutMinutes, identityType
'@
        quantumWorkspaces = @'
resources | where type =~ "microsoft.quantum/workspaces"
| extend apiKeyEnabled = tobool(properties.apiKeyEnabled)
| extend identityType = tostring(identity.type)
| extend providerCount = array_length(properties.providers)
| project name, resourceGroup, apiKeyEnabled, identityType, providerCount
'@
        nutanixNodes = @'
resources | where type =~ "microsoft.nutanix/nodes"
| extend skuName = tostring(sku.name)
| project name, resourceGroup, skuName
'@
        # ---- FinOps / DevOps Capability enumerations (AB#6826/AB#6827, Feature AB#6749) --------
        # Every query in this block is ARM/Resource Graph, Reader-scoped, and NEVER gated behind
        # the EA/MCA billing permission system or Azure DevOps org access -- that gate only
        # applies to the Cost Management API pull and the ADO REST calls, both handled by the
        # Import-ScoutCostInventory / Import-ScoutDevOpsCapability ingestors, not here. See
        # docs/frameworks/finops-review-question-set.md and
        # docs/frameworks/devops-capability-question-set.md.
        #
        # microsoft.capacity/reservationorders/reservations IS indexed by Resource Graph --
        # confirmed by the existing General/Reservations inventory collector, which matches this
        # exact type against the same `resources` table (ResourceTypeMatching: SinglePass).
        reservations = @'
resources | where type =~ "microsoft.capacity/reservationorders/reservations"
| project id, name, subscriptionId, provisioningState = tostring(properties.provisioningState),
          sku = tostring(sku.name)
'@
        # microsoft.devopsinfrastructure/pools (Managed DevOps Pools -- DEVOPS-OPS-01), and the
        # four Dev Center / testing / chaos service types DEVOPS-OPS-02/03 read, are all plain
        # ARM resource types with existing General/DevOps declarative collectors that already
        # match them against `resources` the same way -- ARG indexing is not new here, only the
        # JSON assessment shape is.
        managedDevOpsPools = @'
resources | where type =~ "microsoft.devopsinfrastructure/pools"
| project name, resourceGroup, subscriptionId
'@
        devCenters = @'
resources | where type in~ ("microsoft.devcenter/devcenters", "microsoft.devcenter/projects")
| project name, resourceGroup, subscriptionId, type
'@
        loadTesting = @'
resources | where type =~ "microsoft.loadtestservice/loadtests"
| project name, resourceGroup, subscriptionId
'@
        chaosExperiments = @'
resources | where type =~ "microsoft.chaos/experiments"
| project name, resourceGroup, subscriptionId
'@
        playwrightTesting = @'
resources | where type =~ "microsoft.azureplaywrightservice/accounts"
| project name, resourceGroup, subscriptionId
'@
        # AB#7084 -- Azure Managed Grafana (microsoft.dashboard/grafana), a real DevOps coverage
        # gap the docs/reference/service-coverage-gap.md audit flagged: "no collector anywhere in
        # the estate". Ordinary ARG-indexed ARM type, Reader-scoped, never gated.
        managedGrafana = @'
resources | where type =~ "microsoft.dashboard/grafana"
| project name, resourceGroup, subscriptionId, sku = tostring(sku.name),
          provisioningState = tostring(properties.provisioningState)
'@
        # ---- DevOps plumbing (AB#7110, Story AB#7059, Feature AB#7069, Epic AB#7099) ------------
        # Seven ordinary ARG-indexed DevOps types the DevOps(12) coverage-doc table listed as "not
        # wired" (the other five -- DevOpsAgentPools/Pipelines/Projects/Repositories/
        # ServiceConnections -- declare the org-level Azure DevOps REST `devops/*` synthetic type,
        # deliberately out of scope, see the file header).
        apiConnections = @'
resources | where type =~ "microsoft.web/connections"
| project id, name, resourceGroup, subscriptionId, location
'@
        appConfigurationStores = @'
resources | where type =~ "microsoft.appconfiguration/configurationstores"
| project id, name, resourceGroup, subscriptionId, location, sku = tostring(sku.name)
'@
        deploymentEnvironmentTypes = @'
resources
| where type in~ ("microsoft.devcenter/devcenters/environmenttypes", "microsoft.devcenter/projects/environmenttypes",
                  "microsoft.devcenter/devcenters/catalogs", "microsoft.devcenter/projects/catalogs")
| project id, name, type, resourceGroup, subscriptionId
'@
        devBoxPools = @'
resources | where type =~ "microsoft.devcenter/projects/pools"
| extend licenseType = tostring(properties.licenseType)
| project id, name, resourceGroup, subscriptionId, location, licenseType
'@
        devCenterNetworkConnections = @'
resources | where type =~ "microsoft.devcenter/networkconnections"
| extend domainJoinType = tostring(properties.domainJoinType)
| project id, name, resourceGroup, subscriptionId, location, domainJoinType
'@
        devTestLabs = @'
resources | where type in~ ("microsoft.devtestlab/labs", "microsoft.devtestlab/schedules")
| project id, name, type, resourceGroup, subscriptionId, location
'@
        labServicesLabs = @'
resources | where type in~ ("microsoft.labservices/labs", "microsoft.labservices/labplans")
| project id, name, type, resourceGroup, subscriptionId, location
'@
        # AB#7064 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- the five Monitor collectors
        # deferred out of the first AB#7064 slice. `manifests/collectors/Monitor/*.psd1` for each
        # already exists and is confirmed ARG-indexed; this wires their query into the assessment
        # payload the same way the first slice wired dataCollectionRules etc. Every projection is
        # a scalar or a count (`array_length`) -- never an array a rule would need `.length` on
        # (AB#5083).
        appInsights = @'
resources
| where type =~ "microsoft.insights/components"
| project id, name, resourceGroup, subscriptionId, location,
          applicationType = tostring(properties.Application_Type),
          flowType = tostring(properties.Flow_Type),
          retentionInDays = toint(properties.RetentionInDays),
          samplingPercentage = tostring(properties.SamplingPercentage),
          ingestionMode = tostring(properties.IngestionMode),
          publicNetworkAccessForIngestion = tostring(properties.publicNetworkAccessForIngestion),
          publicNetworkAccessForQuery = tostring(properties.publicNetworkAccessForQuery),
          // AB#9300 phase 4. These two properties are PascalCase in the ARM payload (Resource Graph
          // keeps the case, and KQL property access is case-sensitive). workspaceBased is a BOOL
          // ONLY -- the workspace resource id itself is not projected.
          workspaceBased = isnotempty(tostring(properties.WorkspaceResourceId)),
          disableLocalAuth = tobool(properties.DisableLocalAuth),
          // AB#9300 (depth wiring): true means IP address masking is turned OFF (full client addresses stored).
          disableIpMasking = tobool(properties.DisableIpMasking)
'@
        workbooks = @'
resources
| where type =~ "microsoft.insights/workbooks"
| project id, name, resourceGroup, subscriptionId, location,
          ['kind'] = tostring(['kind']),
          category = tostring(properties.category),
          sourceId = tostring(properties.sourceId),
          version = tostring(properties.version)
'@
        privateLinkScopes = @'
resources
| where type =~ "microsoft.insights/privatelinkscopes"
| project id, name, resourceGroup, subscriptionId, location,
          accessMode = tostring(properties.accessModeSettings.queryAccessMode),
          ingestionAccessMode = tostring(properties.accessModeSettings.ingestionAccessMode),
          privateEndpointConnectionCount = array_length(properties.privateEndpointConnections),
          scopedResourceCount = array_length(properties.scopedResources)
'@
        workspaceSolutions = @'
resources
| where type =~ "microsoft.operationsmanagement/solutions"
| project id, name, resourceGroup, subscriptionId, location,
          workspaceResourceId = tostring(properties.workspaceResourceId),
          planName = tostring(plan.name),
          planPublisher = tostring(plan.publisher),
          planProduct = tostring(plan.product)
'@
        # `AppInsightsAvailabilityTests.psd1` and `AppInsightsWebTests.psd1` both match
        # `microsoft.insights/webtests` -- AvailabilityTests carries no `AdditionalFilter` (every
        # Kind), WebTests filters `$_.KIND -eq 'standard'` (a strict subset). One combined query
        # over every webtest row, carrying `kind` per row, reproduces both manifests' scope without
        # a second identical ARG round-trip; a consumer that needs the WebTests-only subset filters
        # this array on `kind -eq 'standard'` the same way the manifest's AdditionalFilter does.
        appInsightsAvailabilityTests = @'
resources
| where type =~ "microsoft.insights/webtests"
| project id, name, resourceGroup, subscriptionId, location,
          ['kind'] = tostring(['kind']),
          enabled = tobool(properties.Enabled),
          frequency = toint(properties.Frequency),
          timeoutSeconds = toint(properties.Timeout),
          syntheticMonitorId = tostring(properties.SyntheticMonitorId),
          testLocationCount = array_length(properties.Locations)
'@
        # AB#7064 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Azure Monitor plumbing.
        # `manifests/collectors/Monitor/*.psd1` for each of the eight types below already exist
        # and are confirmed ARG-indexed (ordinary `resources`-table rows, not a synthetic AZSC/*
        # sweep); this only wires their query into the assessment payload the way AB#7065/7066
        # wired maintenanceConfigurations/policyDefinitions. Every projection is a scalar or a
        # count (`array_length`) -- never an array a rule would need `.length` on (AB#5083).
        dataCollectionRules = @'
resources
| where type =~ "microsoft.insights/datacollectionrules"
| project id, name, resourceGroup, subscriptionId, location,
          dataCollectionEndpointId = tostring(properties.dataCollectionEndpointId),
          hasLogAnalyticsDestination = isnotnull(properties.destinations.logAnalytics),
          dataFlowCount = array_length(properties.dataFlows),
          immutableId = tostring(properties.immutableId)
'@
        dataCollectionEndpoints = @'
resources
| where type =~ "microsoft.insights/datacollectionendpoints"
| project id, name, resourceGroup, subscriptionId, location,
          publicNetworkAccess = tostring(properties.networkAcls.publicNetworkAccess),
          configurationAccessEndpoint = tostring(properties.configurationAccess.endpoint),
          immutableId = tostring(properties.immutableId)
'@
        actionGroups = @'
resources
| where type =~ "microsoft.insights/actiongroups"
| project id, name, resourceGroup, subscriptionId,
          enabled = tobool(properties.enabled),
          groupShortName = tostring(properties.groupShortName),
          emailReceiverCount = array_length(properties.emailReceivers),
          smsReceiverCount = array_length(properties.smsReceivers),
          webhookReceiverCount = array_length(properties.webhookReceivers)
'@
        autoscaleSettings = @'
resources
| where type =~ "microsoft.insights/autoscalesettings"
| project id, name, resourceGroup, subscriptionId, location,
          enabled = tobool(properties.enabled),
          targetResourceUri = tostring(properties.targetResourceUri),
          profileCount = array_length(properties.profiles)
'@
        metricAlertRules = @'
resources
| where type =~ "microsoft.insights/metricalerts"
| project id, name, resourceGroup, subscriptionId,
          enabled = tobool(properties.enabled),
          severity = toint(properties.severity),
          autoMitigate = tobool(properties.autoMitigate),
          scopeCount = array_length(properties.scopes),
          actionGroupCount = array_length(properties.actions),
          targetResourceType = tostring(properties.targetResourceType)
'@
        scheduledQueryRules = @'
resources
| where type =~ "microsoft.insights/scheduledqueryrules"
| project id, name, resourceGroup, subscriptionId,
          enabled = tobool(properties.enabled),
          severity = toint(properties.severity),
          autoMitigate = tobool(properties.autoMitigate),
          ['kind'] = tostring(properties.kind),
          scopeCount = array_length(properties.scopes)
'@
        # AB#9300 phase 4. `category` is the value an alert's condition pins the activity-log
        # category to (Administrative / ServiceHealth / ResourceHealth / Security / ...): the `equals`
        # of the allOf[] entry whose field is "category". It is null when no entry names one. The
        # condition array is swapped for a one-element placeholder when absent/empty so mv-apply can
        # never drop the rule row (AB#6845).
        activityLogAlertRules = @'
resources
| where type =~ "microsoft.insights/activitylogalerts"
| extend enabled = tobool(properties.enabled),
         scopeCount = array_length(properties.scopes),
         actionGroupCount = array_length(properties.actions.actionGroups)
// Resource Graph has no mv-apply (it is rejected as a parse error), so the condition list is
// expanded and summarised back to one row per rule. The empty/absent list is swapped for a
// one-element placeholder so the row is never dropped (AB#6845, AB#9300; live-verified).
| extend conditionArr = iff(coalesce(toint(array_length(properties.condition.allOf)), 0) > 0, properties.condition.allOf, dynamic([{}]))
| mv-expand cond = conditionArr
| extend conditionCategory = iff(tostring(cond.field) =~ "category", tostring(cond.equals), "")
| summarize category = max(conditionCategory) by id, name, resourceGroup, subscriptionId, enabled, scopeCount, actionGroupCount
| project id, name, resourceGroup, subscriptionId, enabled, scopeCount, actionGroupCount, category
'@
        smartDetectorAlertRules = @'
resources
| where type =~ "microsoft.alertsmanagement/smartdetectoralertrules"
| project id, name, resourceGroup, subscriptionId,
          state = tostring(properties.state),
          severity = tostring(properties.severity),
          frequency = tostring(properties.frequency),
          actionGroupCount = array_length(properties.actionGroups.groupIds)
'@
    }

    # ---- category tagging (AB#5057 follow-up) ----
    # Which manifest `Collect` categories need each query's output, derived from
    # every rule file's `query:` JSONPath (see .NOTES). '*' means "always run"
    # regardless of the requested categories.
    $queryCategories = @{
        subscriptions       = @('*')
        virtualNetworks     = @('Networking')
        subnets             = @('Networking', 'Compute')
        azureFirewalls      = @('Networking')
        firewallPolicyRuleGroups = @('Networking', 'Security')
        vpnGateways         = @('Networking')
        # caf.security (CAF-SEC-03/06), caf.ai (CAF-AI-04), caf.iot (CAF-IOT-05)
        # all filter networking.privateEndpoints by target — those categories need
        # this query too, not just Networking.
        privateEndpoints    = @('Networking', 'Security', 'AI', 'IoT')
        privateDnsZones     = @('Networking', 'Security')
        nsgPublicInbound    = @('Networking', 'Security')
        # AB#7110 -- 13 ordinary ARG-indexed Networking types.
        applicationGateways = @('Networking')
        bastionHosts        = @('Networking')
        networkConnections  = @('Networking')
        expressRouteCircuits = @('Networking')
        frontDoors          = @('Networking')
        loadBalancers       = @('Networking')
        natGateways         = @('Networking')
        networkInterfaces   = @('Networking')
        networkWatchers     = @('Networking')
        publicDnsZones      = @('Networking')
        routeTables         = @('Networking')
        trafficManagerProfiles = @('Networking')
        virtualWans         = @('Networking')
        # AB#6928 -- connectivity relationship detail.
        vnetPeerings        = @('Networking')
        vpnConnections      = @('Networking')
        localNetworkGateways = @('Networking')
        virtualHubs         = @('Networking')
        # AB#7091 -- Networking coverage-gap close-out.
        cdnProfiles         = @('Networking')
        networkManagers     = @('Networking')
        firewallPolicies    = @('Networking', 'Security')
        networkFunctions    = @('Networking')
        # AB#9300 phase 4 -- Networking types that had no dataset. A public IP is also a cost
        # (orphaned address) and a security (DDoS protection) review subject, the same reasoning
        # orphanedPips is tagged Compute/Cost/Management; flow logs are network telemetry, so
        # Monitor needs them as well as Networking and Security.
        publicIPAddresses   = @('Networking', 'Security', 'Cost', 'Management')
        flowLogs            = @('Networking', 'Security', 'Monitor')
        virtualMachines     = @('Compute')
        # AB#9300 phase 4 -- Virtual Machine Scale Sets had no dataset.
        virtualMachineScaleSets = @('Compute')
        # caf.billing (CAF-BIL-02/03) and waf.cost both need these under Management
        # and Compute/Cost respectively.
        orphanedDisks       = @('Compute', 'Cost', 'Management')
        orphanedPips        = @('Compute', 'Cost', 'Management')
        diagnosticCoverage  = @('Monitor', 'Management')
        deployments         = @('Monitor', 'Management')
        storageAccounts     = @('Storage')
        sqlDatabases        = @('Databases')
        # waf.security (WAF-SE-03) filters domains.databases.sqlServers too.
        sqlServers          = @('Databases', 'Security')
        sqlDefenderPricing  = @('Databases')
        webApps             = @('Web')
        aksClusters         = @('Containers')
        containerRegistries = @('Containers')
        # AB#7110 -- 4 ordinary ARG-indexed Containers types.
        openShiftClusters   = @('Containers')
        containerApps       = @('Containers')
        containerAppEnvironments = @('Containers')
        containerGroups     = @('Containers')
        keyVaults           = @('Security')
        # AB#7063 -- ordinary Networking-typed resources that are also Security-scoped review
        # subjects (same reasoning as firewallPolicyRuleGroups/nsgPublicInbound above).
        wafPolicies               = @('Networking', 'Security')
        ddosProtectionPlans       = @('Networking', 'Security')
        applicationSecurityGroups = @('Networking', 'Security')
        # The cross-resource rule set spans categories by definition, so its sources must be
        # gathered whenever EITHER side's category was asked for -- a -Category Compute run that
        # skipped backupProtectedItems would silently Pass "every VM has a backup" (AB#6835).
        backupProtectedItems = @('Compute', 'Management', 'Security')
        snapshots           = @('Compute', 'Storage', 'Cost', 'Management')
        managedDisks        = @('Compute', 'Storage', 'Cost', 'Management')
        diskEncryptionSets  = @('Compute', 'Storage', 'Security')
        migrateProjects     = @('Migration')
        migrationServices   = @('Migration')
        discoverySites      = @('Migration')
        cognitiveAccounts   = @('AI')
        arcServers          = @('Hybrid')
        # AB#7107/AB#7108 -- Azure Update Manager patch state spans Azure VMs (Compute) and
        # Arc-enabled servers (Hybrid) equally, and the owner named Update Manager itself as core
        # Management-pillar data (AB#7059's description), so all three categories must gather it.
        patchAssessments    = @('Compute', 'Hybrid', 'Management')
        patchInstallations  = @('Compute', 'Hybrid', 'Management')
        arcExtensions       = @('Hybrid')
        azureLocalClusters  = @('Hybrid')
        logicalNetworks     = @('Hybrid')
        # AB#7061 -- Azure Local child resources (gallery/marketplace images, storage containers,
        # remaining Arc-adjacent types).
        customLocations          = @('Hybrid')
        arcDataControllers       = @('Hybrid')
        arcGateways              = @('Hybrid')
        arcKubernetes            = @('Hybrid')
        arcResourceBridge        = @('Hybrid')
        arcSqlManagedInstances   = @('Hybrid')
        arcSqlServers            = @('Hybrid')
        galleryImages            = @('Hybrid')
        marketplaceGalleryImages = @('Hybrid')
        storageContainers        = @('Hybrid')
        eventHubNamespaces  = @('Integration')
        apiManagement       = @('Integration')
        serviceBusNamespaces = @('Integration')
        # AB#9300 phase 4 -- Event Grid topics, domains and namespaces had no dataset.
        eventGrid           = @('Integration')
        iotHubs             = @('IoT')
        dpsInstances        = @('IoT')
        digitalTwinsInstances = @('IoT')
        iotOperationsInstances = @('IoT')
        synapseWorkspaces   = @('Analytics')
        purviewAccounts     = @('Analytics')
        # AB#7110 -- 3 ordinary ARG-indexed Analytics types.
        databricksWorkspaces = @('Analytics')
        dataExplorerClusters = @('Analytics')
        streamAnalyticsJobs  = @('Analytics')
        # AB#7082 -- Analytics coverage-gap closeout, 6 further ordinary ARG-indexed types.
        analysisServicesServers   = @('Analytics')
        dataFactories             = @('Analytics')
        dataShareAccounts         = @('Analytics')
        hdInsightClusters         = @('Analytics')
        powerBIEmbeddedCapacities = @('Analytics')
        fabricCapacities          = @('Analytics')
        logAnalyticsWorkspaces = @('Management', 'Monitor')
        # AB#7065 (Azure Update Manager) — patch-schedule coverage spans the ordinary Management
        # pillar and the Azure Local operational checklist (waf.azurelocal.operational.yaml's
        # Update Manager composite item), so both categories must gather it.
        maintenanceConfigurations = @('Management', 'Hybrid')
        # AB#6818 (AI workload assessment) — waf.ai.yaml's WAF-AI-* rules.
        mlWorkspaces        = @('AI')
        searchServices      = @('AI')
        # AB#7086 (folds in AB#7071) -- AI + Machine Learning coverage-gap close-out.
        videoIndexerAccounts = @('AI')
        healthBots            = @('AI')
        planetaryComputerGeoCatalogs = @('AI')
        # AB#6819 (AVD workload assessment) — waf.avd.yaml's WAF-AVD-* rules. AVD-on-Azure-Local
        # is Compute + Hybrid data, so both categories must gather these, not just one.
        avdHostPools        = @('Compute', 'Hybrid')
        avdSessionHosts     = @('Compute', 'Hybrid')
        avdScalingPlans     = @('Compute', 'Hybrid')
        avdWorkspaces       = @('Compute', 'Hybrid')
        # NOTE: logicalNetworks is already declared once above (Hybrid, line ~827) -- not
        # re-declared here, see the AB#6803 collector-declaration comment for why.
        # avs.workload (WAF-AVS-*) and caf.avslandingzone (AVS-*) both read this -- AB#6820.
        privateClouds       = @('Compute')
        # AB#7088 (folds in AB#7071) -- Compute coverage-gap close-out.
        computeFleets       = @('Compute')
        batchAccounts       = @('Compute')
        dedicatedHostGroups = @('Compute')
        vmImageTemplates    = @('Compute')
        quantumWorkspaces   = @('Compute')
        nutanixNodes        = @('Compute')
        reservations        = @('FinOps', 'Cost', 'Management')
        managedDevOpsPools  = @('DevOps', 'Management')
        devCenters          = @('DevOps', 'Management')
        loadTesting         = @('DevOps', 'Management')
        chaosExperiments    = @('DevOps', 'Management')
        playwrightTesting   = @('DevOps', 'Management')
        managedGrafana      = @('DevOps', 'Management')
        # AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Databases plumbing.
        cosmosDbAccounts         = @('Databases')
        mariaDbServers           = @('Databases')
        mySqlServers             = @('Databases')
        mySqlFlexibleServers     = @('Databases')
        postgreSqlFlexibleServers = @('Databases')
        redisCaches              = @('Databases')
        sqlManagedInstances      = @('Databases')
        sqlManagedInstanceDatabases = @('Databases')
        sqlElasticPools          = @('Databases')
        sqlVirtualMachines       = @('Databases')
        # AB#7090 (Story AB#7071/AB#7059, Feature AB#7069, Epic AB#7099) -- Databases
        # coverage-gap close-out.
        documentDbMongoClusters  = @('Databases')
        managedCassandraClusters = @('Databases')
        # AB#7110 -- Web plumbing.
        appServiceCertificates   = @('Web')
        appServiceDomains        = @('Web')
        appServiceEnvironments   = @('Web')
        appServicePlans          = @('Web')
        communicationServices    = @('Web')
        webAppDeploymentSlots    = @('Web')
        fluidRelayServers        = @('Web')
        notificationHubNamespaces = @('Web')
        signalRServices          = @('Web')
        springApps               = @('Web')
        staticWebApps            = @('Web')
        webPubSubServices        = @('Web')
        # AB#7110 -- Security plumbing (wafPolicies/ddosProtectionPlans/applicationSecurityGroups
        # already tagged above via AB#7063).
        # AB#7089 -- Security coverage-gap close-out.
        attestationProviders      = @('Security')
        appComplianceReports      = @('Security')
        artifactSigningAccounts   = @('Security')
        cloudHsmClusters          = @('Security')
        confidentialLedgers       = @('Security')
        entraDomainServices       = @('Security')
        managedHsms               = @('Security')
        sentinelWorkspaces        = @('Security')
        # AB#7110 -- Storage plumbing.
        edgeHardwareCenterOrders  = @('Storage')
        elasticSanVolumeGroups    = @('Storage')
        netAppVolumes             = @('Storage')
        partnerStorageResources   = @('Storage')
        storageSyncServices       = @('Storage')
        # AB#7087 -- Storage coverage-gap close-out.
        managedLustreFilesystems   = @('Storage')
        storageTasks               = @('Storage')
        storageDiscoveryWorkspaces = @('Storage')
        storageMovers              = @('Storage')
        # AB#7110 -- Management plumbing.
        advisorScores                = @('Management')
        automationAccounts           = @('Management')
        recoveryVaultBackupPolicies  = @('Management')
        lighthouseDelegations        = @('Management')
        # AB#7085 -- Management and governance coverage-gap plumbing (managedGrafana already
        # tagged 'DevOps','Management' above via AB#7084 -- not re-declared here).
        automanageConfigurationProfiles   = @('Management')
        managedApplications               = @('Management')
        resourceMoverCollections          = @('Management')
        defenderEasmWorkspaces            = @('Management')
        # AB#7110 -- Identity plumbing.
        managedIdentities         = @('Identity')
        # AB#7110 -- DevOps plumbing.
        apiConnections             = @('DevOps')
        appConfigurationStores     = @('DevOps')
        deploymentEnvironmentTypes = @('DevOps')
        devBoxPools                = @('DevOps')
        devCenterNetworkConnections = @('DevOps')
        devTestLabs                = @('DevOps')
        labServicesLabs            = @('DevOps')
        # AB#7064 -- dataCollectionRules/dataCollectionEndpoints are also tagged Hybrid: they are
        # the AMA-agent plumbing Arc-enabled servers and Azure Local clusters route telemetry
        # through, the same reasoning logAnalyticsWorkspaces above is tagged Management+Monitor.
        dataCollectionRules    = @('Monitor', 'Hybrid')
        dataCollectionEndpoints = @('Monitor', 'Hybrid')
        actionGroups            = @('Monitor')
        autoscaleSettings       = @('Monitor')
        metricAlertRules        = @('Monitor')
        scheduledQueryRules     = @('Monitor')
        activityLogAlertRules   = @('Monitor')
        smartDetectorAlertRules = @('Monitor')
        # AB#7064 -- ordinary Monitor-native resources, same category as the first AB#7064 slice.
        appInsights                  = @('Monitor')
        workbooks                    = @('Monitor')
        privateLinkScopes            = @('Monitor')
        workspaceSolutions           = @('Monitor')
        appInsightsAvailabilityTests = @('Monitor')
        # AB#9300 phase 4, batch 2 -- shaped datasets with NO typed query (one ARM GET per parent,
        # collected by the ARM-child sweep and shaped from its rows). Nothing selects typed queries
        # by these keys, so they are not consulted by the -Categories filter above; they record
        # which categories' rules read each dataset, so a category-scoped sweep can be derived from
        # one place and so Collect.Phase4Batch2.Tests can hold the map and the contract together.
        blobServiceProperties    = @('Storage', 'Security')
        fileServiceProperties    = @('Storage', 'Security')
        lifecyclePolicies        = @('Storage')
        sqlServerAuditing        = @('Databases', 'Security', 'Monitor')
        sqlFailoverGroups        = @('Databases')
        redisEnterpriseDatabases = @('Databases', 'Security')
        webAppConfig             = @('Web', 'Security')
        webAppBasicAuth          = @('Web', 'Security')
        eventHubGeoDr            = @('Integration')
    }

    $runAllCategories =(-not $Categories) -or (@($Categories).Count -eq 0) -or ($Categories -contains '*')
    $selectedKeys = if ($runAllCategories) {
        $q.Keys
    }
    else {
        $q.Keys | Where-Object {
            $cats = $queryCategories[$_]
            $cats -and (($cats -contains '*') -or ($Categories | Where-Object { $cats -contains $_ }))
        }
    }

    function Invoke-Arg {
        param([string] $Query, [string] $SubscriptionId, [switch] $OmitManagementGroup)
        $rows = @(); $skip = 0
        do {
            # Search-AzGraph rejects -Skip 0 (ValidateRange minimum is 1) — omit it on the first page.
            $params = @{ Query = $Query; First = 1000; ErrorAction = 'Stop' }
            if ($skip -gt 0) { $params.Skip = $skip }
            # -ManagementGroup and -Subscription are DIFFERENT, mutually exclusive
            # Search-AzGraph parameter sets (ManagementGroupScopedQuery vs.
            # SubscriptionScopedQuery) — passing both throws an ambiguous-parameter-set
            # error, so a per-subscription call (below, AB#397) always omits
            # -ManagementGroup regardless of whether one was supplied for this run.
            if ($ManagementGroupId -and -not $OmitManagementGroup) { $params.ManagementGroup = $ManagementGroupId }
            if ($SubscriptionId) { $params.Subscription = @($SubscriptionId) }
            # AB#6779. `@(Search-AzGraph @params)` collects the PSResourceGraphResponse WRAPPER as
            # a single element rather than the rows -- always, not only when the result is empty.
            # That made $batch.Count permanently 1, so this loop's `-eq 1000` condition could NEVER
            # fire and every query here was silently capped at its first page. Reading `.Data` is
            # the only shape that behaves the same whether the result is empty or not.
            # Assigned in STATEMENTS, not as `$batch = if (...) { @($response.Data) }`: an if-block
            # yields its body through the output stream and an EMPTY array contributes zero objects
            # to it, so the expression form assigns $null on exactly the empty result this handles,
            # and `$batch.Count` below then throws under StrictMode.
            $response = Search-AzGraph @params
            $batch = @()
            if ($null -ne $response -and $response.PSObject.Properties['Data']) {
                $batch = @($response.Data)
            }
            elseif ($null -ne $response) {
                $batch = @($response)
            }
            $rows += $batch; $skip += 1000
        } while ($batch.Count -eq 1000)
        return , $rows
    }

    # A small set of ARG/ARM errors are documented, KNOWN FALSE POSITIVES — most
    # commonly a "resource provider not registered" condition reported for a
    # subscription that Resource Graph can (and does) still query successfully
    # (AB#399). These are noise, not a real collection gap: log at Verbose and move
    # on without a warning or a per-subscription retry.
    function Test-ScoutKnownNoiseError([string] $Message) {
        return [bool]($Message -match '(?i)resource provider.*not\s+registered' -or
                       $Message -match '(?i)MissingSubscriptionRegistration' -or
                       $Message -match '(?i)SubscriptionNotRegistered')
    }

    # Invalid KQL is deterministic. Repeating the same parser-rejected text once per
    # subscription cannot recover data and turned six bad projections into 96 warnings and
    # roughly two minutes of wasted calls in the audited run.
    function Test-ScoutDeterministicQueryError([string] $Message) {
        return [bool]($Message -match '(?i)\bBadRequest\b' -or
                       $Message -match '(?i)\bInvalidQuery\b' -or
                       $Message -match '(?i)\bParserFailure\b' -or
                       $Message -match '(?i)query\s+is\s+invalid')
    }

    # Issue #104. A typed query that does not answer returns an EMPTY array, which is also what "this estate has none"
    # looks like. Every query that did not answer in full is recorded here (key, scopes asked, scopes that failed, what to
    # tell the reader) and ends up in `_meta.failedQueries`, which makes every rule reading that dataset NotAssessed.
    $queryFailures = [System.Collections.Generic.List[object]]::new()
    function Add-ScoutQueryFailure {
        param([string] $Key, [int] $Asked, [int] $Failed, [string] $Scope)
        $queryFailures.Add([pscustomobject]@{
                Key = $Key; Asked = $Asked; Failed = $Failed
                Reason = "The Resource Graph query for '$Key' did not answer for $Failed of $Asked $Scope; the dataset is empty or partial, not clean. Checks that read it are Not assessed."
            })
    }

    function Invoke-CollectQuery {
        param([string] $Key, [string] $Query, [string[]] $SubscriptionIds)
        try {
            return Invoke-Arg -Query $Query
        }
        catch {
            $errText = $_.Exception.Message

            # AB#399 — known noise: log at Verbose only, no retry, no warning.
            if (Test-ScoutKnownNoiseError $errText) {
                Write-Verbose "Invoke-Collect: query '$Key' hit the known false 'resource provider not registered' condition — ignoring (AB#399): $errText"
                # `return @()` (without the leading comma) gets pipeline-UNROLLED to
                # zero output objects -- the caller's `$r[$k] = Invoke-CollectQuery ...`
                # would capture $null instead of an empty array. The unary comma
                # prevents that (same idiom Invoke-Arg already uses for `$rows`).
                return , @()
            }

            if (Test-ScoutDeterministicQueryError $errText) {
                Write-Warning "Invoke-Collect: query '$Key' was rejected as invalid and will not be retried per subscription: $errText"
                Add-ScoutQueryFailure -Key $Key -Asked 1 -Failed 1 -Scope 'query scope(s)'
                return , @()
            }

            # AB#398 — an AuthorizationFailed error on an MG-scoped query is almost
            # always a missing Reader assignment AT THE MANAGEMENT GROUP (a Reader
            # role at subscription scope alone does not satisfy an MG-scoped ARG
            # query), so surface that as an explicit, actionable hint.
            if ($ManagementGroupId -and $errText -match '(?i)AuthorizationFailed') {
                Write-Warning "Invoke-Collect: query '$Key' failed with AuthorizationFailed while scoped to management group '$ManagementGroupId'. Hint: assign the caller (user or service principal) the Reader role at the '$ManagementGroupId' management group scope — a Reader role assigned only at a subscription underneath it is not sufficient for a management-group-scoped Resource Graph query."
            }
            else {
                Write-Warning "Invoke-Collect: query '$Key' failed: $errText"
            }

            # AB#397 — fall back to one query per known subscription instead of losing
            # the whole dataset for this resource type: a single subscription with a
            # transient/DNS/token problem must not blank out every OTHER
            # subscription's data for the same query.
            if (-not $SubscriptionIds -or @($SubscriptionIds).Count -eq 0) {
                Add-ScoutQueryFailure -Key $Key -Asked 1 -Failed 1 -Scope 'query scope(s)'
                return , @()
            }

            $rows = @()
            $subscriptionFailures = 0
            foreach ($subId in $SubscriptionIds) {
                try { $rows += Invoke-Arg -Query $Query -SubscriptionId $subId -OmitManagementGroup }
                catch {
                    $subErrText = $_.Exception.Message
                    if (Test-ScoutKnownNoiseError $subErrText) {
                        Write-Verbose "Invoke-Collect: query '$Key' hit the known false 'resource provider not registered' condition for subscription '$subId' — ignoring (AB#399): $subErrText"
                        continue
                    }
                    $subscriptionFailures++
                    Write-Warning "Invoke-Collect: query '$Key' failed for subscription '$subId' — skipping this subscription and continuing with the rest (AB#397): $subErrText"
                }
            }
            if ($subscriptionFailures -gt 0) {
                Add-ScoutQueryFailure -Key $Key -Asked @($SubscriptionIds).Count -Failed $subscriptionFailures -Scope 'subscription(s)'
            }
            return , $rows
        }
    }

    $r = @{}

    # ---- reuse an inventory pass instead of re-querying Azure (AB#5543) ----
    # Start-AZSCGraphExtraction already projects the FULL `properties` bag from `resources`,
    # `networkresources` and `resourcecontainers`, which is a superset of what the typed queries
    # above re-fetch. When those rows are handed in, shape them locally so the run costs one
    # collection pass instead of two.
    #
    # `sqlDefenderPricing` is deliberately NOT satisfiable this way: it reads the
    # SecurityResources table (Microsoft.Security/pricings), which inventory only touches under
    # -SecurityCenter and then filters to microsoft.security/assessments. It still goes to ARG.
    #
    # AB#5648 inverted the default: when NO rows were handed in and -Source is 'Inventory'
    # (the default), this function now makes that single raw pass ITSELF rather than falling
    # through to 35 typed queries. `-Source TypedQueries` opts back into the typed pack.
    $rawInventory = $FromInventory
    if (-not $rawInventory -and $Source -eq 'Inventory') {
        if (-not (Get-Command Get-ScoutRawInventory -ErrorAction SilentlyContinue)) {
            . (Join-Path $PSScriptRoot 'Get-ScoutRawInventory.ps1')
        }
        try {
            # Only the three tables ConvertFrom-ScoutInventory actually shapes from. The
            # -Include* tables (support tickets, backup, AVD, advisor, security assessments)
            # feed inventory REPORT collectors, not assessment scalars, so collecting them here
            # would be round-trips for rows nothing downstream of this function reads.
            #
            # -IncludeTags is REQUIRED here, not optional. The canonical contract's top-level
            # `tags` key is aggregated from `subscriptions[*].tags` (AB#367), and
            # ConvertFrom-ScoutInventory reads that straight off the raw container row. The raw
            # pass omits the `tags` COLUMN unless asked, so without this switch the inverted
            # path would return `tags = @()` for every estate while the typed path returned the
            # real aggregation -- a silently empty report section, not an error. Found by the
            # path-equivalence test below, not by a live run.
            #
            # -IncludeBackupResources is the ONE -Include* switch this path does need, added by
            # AB#6835. Its rationale above -- "the -Include* tables feed inventory REPORT
            # collectors, not assessment scalars" -- was true when written and is not true for
            # this one: `recoveryservicesresources` carries the backup protected items that
            # XR-BKP-01 ("which VMs have no backup") joins virtual machines against, and no other
            # table can supply them. It is a fifth Resource Graph round-trip on the default
            # assessment collect, up from four, and it is the only round-trip AB#6741 added.
            #
            # Tenant-wide collection is the AB#6755 half. Management groups, custom role
            # definitions, policy definitions and policy set definitions are what the Landing
            # Zone, AVS Landing Zone, Cloud Governance and CASA assessments score, and no
            # production caller had ever set the switch that collects them -- so those four
            # rule sets were reading empty arrays and passing. It is unconditional now and there
            # is no parameter here to set: Get-ScoutRawInventory always collects it.
            #
            # -TenantWideDefinitionsOnly keeps the price honest: this path wants the four
            # envelopes, not the five inventory-report datasets the same sweep can return, so
            # it pays two REST calls per subscription rather than seven. -SkipApiResourceSweep
            # is deliberately NOT set, because the policy definitions are the point.
            # -IncludeUpdateManagerResources (AB#7107 AB#7108, Story AB#7059, Feature AB#7069,
            # Epic AB#7099) is the second -Include* switch this path needs, added the same way
            # -IncludeBackupResources was by AB#6835 above: `patchassessmentresources` and
            # `patchinstallationresources` are their OWN Resource Graph tables (NOT part of the
            # default `resources`/`networkresources` pass), so nothing short of asking for them by
            # name ever returns Update Manager's patch state. Two more Resource Graph round-trips
            # on the default assessment collect, same tradeoff class as the backup-items call.
            $rawArgs = @{
                IncludeTags = $true; IncludeBackupResources = $true; TenantWideDefinitionsOnly = $true
                IncludeUpdateManagerResources = $true; CollectBillingEvidence = $true
                CollectEntraDiagnosticSettings = $true
            }
            if ($ManagementGroupId) { $rawArgs.ManagementGroupId = $ManagementGroupId }
            elseif ($TenantID) {
                # Name the tenant's subscriptions explicitly, as the inventory path does. Without
                # -Subscription, Search-AzGraph falls back to whatever subscriptions the current Az
                # context lists, and in a multi-tenant assessment-only run that list was empty for
                # the second tenant: every Resource Graph query failed with
                # NoValidSubscriptionsInQueryRequest ("Given: ''") and the tenant's assessment
                # stopped after eight seconds. Best effort: if the listing itself fails, keep the
                # old context-default behaviour rather than failing here.
                try {
                    $tenantSubscriptionIds = @(Get-AzSubscription -TenantId $TenantID -ErrorAction Stop -WarningAction SilentlyContinue |
                        Where-Object { -not $_.PSObject.Properties['State'] -or [string]$_.State -in @('Enabled', 'Warned', 'PastDue') } |
                        ForEach-Object { [string]$_.Id } | Where-Object { $_ } | Select-Object -Unique)
                    if ($tenantSubscriptionIds.Count -gt 0) { $rawArgs.SubscriptionIds = $tenantSubscriptionIds }
                    Write-Verbose "Invoke-Collect: scoping Resource Graph to $($tenantSubscriptionIds.Count) subscription(s) in tenant $TenantID."
                }
                catch { Write-Warning "Invoke-Collect: could not list the subscriptions in tenant '$TenantID'; Resource Graph will use the current Azure context's subscriptions: $($_.Exception.Message)" }
            }
            # AB#6803 -- -IncludeAzureLocalArm turns on BOTH switches this needs:
            # -IncludeArmChildResources (the per-parent AzureLocalVirtualMachineInstances sweep)
            # and dropping -TenantWideDefinitionsOnly to $false (the fuller ARM REST sweep that
            # actually issues the Arc-sites call -- see Get-ScoutApiResources, which gates that
            # call behind `-not $DefinitionsOnly`). The four -DefinitionsOnly envelopes
            # (management groups, custom roles, policy/policy-set definitions) are still
            # collected either way; this only adds calls, never removes any.
            # Diagnostic settings are an ARM extension resource that Resource Graph never indexes,
            # so the only way to measure coverage is the per-resource ResourceDiagnosticSettings
            # sweep (one GET per resource of the ~20 types it visits). Without it CAF-MGT-01/05
            # and WAF-OE-01 have nothing true to score (AB#9300).
            #
            # AB#9300 phase 4, batch 2 adds eight more per-resource sweeps for settings the
            # Well-Architected service guides check and Resource Graph omits (blob/file service
            # settings, SQL auditing and failover groups, web app configuration and basic-auth
            # policies, Event Hubs geo-DR, Redis Enterprise databases). Each is one GET per parent
            # (two for the web basic-auth policies). Get-ScoutArmChildResource makes these, and the
            # diagnostic sweep, 8 at a time: sequentially a call costs 0.35-0.6 s (so ~4 min for 200
            # storage accounts and ~3 min for 100 web apps), in parallel the same GETs took 1/7th to
            # 1/9th of the time on the dev VM (110 GETs: 39.5 s -> 4.1 s), with identical rows,
            # source operations and health. The raw pass keeps only an allow-list of scalar settings
            # from each response -- never a key, app setting, connection string or partner resource id.
            $rawArgs.IncludeArmChildResources = $true
            #
            # AB#9300, 3.18.19 adds thirteen Azure VMware Solution datasets for the CHILDREN of a
            # private cloud (clusters, datastores, placement policies, add-ons, Global Reach
            # connections, authorizations, cloud links, the NSX workload network, iSCSI paths,
            # maintenances), which Resource Graph does not index. They cost nothing when the estate
            # has no private cloud -- the sweep finds no parent and makes no request -- and otherwise
            # one GET per private cloud per dataset plus two per cluster, fetched in parallel. Rows
            # carry an allow-list of scalars, counts and booleans, never a licence key, an
            # authorization key or a peer circuit id.
            #
            # AB#9300 (depth wiring) adds StorageLifecyclePolicies: one GET per blob-capable storage
            # account (a 404 means no policy), 8 at a time with the datasets above. A 200-account estate
            # pays about 25 s more; the dataset was already read by the inventory run, it just never
            # reached collect.json. Reduced to counts per account by ConvertFrom-ScoutInventory.
            $rawArgs.ArmChildDataset = @(
                'ResourceDiagnosticSettings'
                'StorageBlobServiceProperties', 'StorageFileServiceProperties', 'StorageLifecyclePolicies'
                'SqlServerAuditing', 'SqlFailoverGroups'
                'WebAppConfig', 'WebAppBasicAuth'
                'EventHubGeoDr', 'RedisEnterpriseDatabases'
                'AvsClusters', 'AvsDatastores', 'AvsPlacementPolicies', 'AvsAddons'
                'AvsGlobalReachConnections', 'AvsAuthorizations', 'AvsCloudLinks'
                'AvsSegments', 'AvsDhcpConfigurations', 'AvsDnsServices', 'AvsGateways'
                'AvsIscsiPaths', 'AvsMaintenances'
                # AB#9300, 3.18.20 -- the depth datasets. Each makes no request when the estate has no parent of its
                # type (a Front Door Standard/Premium profile, a SQL database or server, an Azure Local cluster, an
                # Event Hubs or Service Bus namespace, a web app, an API Management service), and otherwise one GET per
                # parent (two levels for Front Door origins and routes), fetched 8 at a time with the datasets above.
                'AfdOriginGroups', 'AfdOrigins', 'AfdEndpoints', 'AfdRoutes', 'AfdCustomDomains', 'AfdSecurityPolicies'
                'SqlDatabaseBackupShortTerm', 'SqlDatabaseBackupLongTerm', 'SqlDatabaseTde'
                'SqlServerFirewallRules', 'SqlServerEncryptionProtector', 'SqlServerSecurityAlertPolicies'
                'AzureLocalUpdateSummaries', 'AzureLocalSecuritySettings', 'AzureLocalArcSettings'
                'EventHubNetworkRuleSets', 'EventHubAuthorizationRules', 'EventHubEntities'
                'ServiceBusNetworkRuleSets', 'ServiceBusAuthorizationRules', 'ServiceBusQueues', 'ServiceBusTopics'
                'WebAppAuth'
                'ApimGlobalPolicy', 'ApimApis', 'ApimNamedValues'
            )
            # ARM deployment history lives in Resource Graph's deploymentresources table, not the
            # resources table. It is what tells the infrastructure-as-code rules (WAF-OE-02/08,
            # CAF-PA, DevOps, Platform Engineering) whether a resource group was deployed from a
            # template; without it those rules could never pass (AB#9300).
            $rawArgs.ResourceGraphDiscoveryTable = @('deploymentresources')
            # ---- sources a combined run's inventory pass reads and this pass did not (issue #102) ----
            # ConvertFrom-ScoutInventory ALWAYS emits every key it can shape, empty when its source
            # rows are absent, and the copy loop below treats "the key exists" as "the dataset was
            # collected" -- so the typed query for these four never ran and each came back as a clean
            # empty array in assessment-only while the combined run returned rows. Each is now asked
            # for explicitly, and only when a dataset that reads it is selected.
            #   avdSessionHosts        -> desktopvirtualizationresources (the combined run reads it with
            #                             -IncludeDesktopVirtualization; every AVD session-host rule
            #                             reads Not assessed without it, even on an estate with hosts)
            #   lighthouseDelegations  -> managedservicesresources (named discovery table)
            #   advisorScores          -> Microsoft.Advisor/advisorScore, ARM REST, one GET per subscription
            #                             (the combined run's orchestration reads it; ADVISOR-SC-01 and
            #                             the Advisor score rules fail or pass on it)
            #   advisor                -> advisorresources, see -IncludeAdvisories above
            if ($selectedKeys -contains 'avdSessionHosts') { $rawArgs.IncludeDesktopVirtualization = $true }
            if ($selectedKeys -contains 'lighthouseDelegations') {
                $rawArgs.ResourceGraphDiscoveryTable = @($rawArgs.ResourceGraphDiscoveryTable) + @('managedservicesresources')
            }
            if ($selectedKeys -contains 'advisorScores') { $rawArgs.IncludeAdvisorScore = $true }
            if ($IncludeAdvisories) { $rawArgs.IncludeAdvisories = $true }
            if ($IncludeAzureLocalArm) {
                $rawArgs.ArmChildDataset = @($rawArgs.ArmChildDataset) + @('AzureLocalVirtualMachineInstances')
                $rawArgs.TenantWideDefinitionsOnly = $false
            }
            $rawInventory = Get-ScoutRawInventory @rawArgs
        }
        catch {
            # The raw pass owns child/API datasets that the typed query pack cannot reproduce
            # (for example the Azure Local virtual machine instances). Falling through would turn those unavailable
            # sources into empty arrays and allow false Pass findings, so the default assessment
            # path must fail closed. The explicit legacy -Source TypedQueries mode remains
            # available to callers that intentionally accept its narrower contract.
            $message = "Invoke-Collect: assessment scoring stopped because the required inventory pass failed. Rerun after restoring access or Azure service health. $($_.Exception.Message)"
            $sourceException = [System.InvalidOperationException]::new($message, $_.Exception)
            $sourceException.Data['AzureScoutFailureKind'] = 'AssessmentSourceUnavailable'
            throw $sourceException
        }
    }

    # A per-table raw failure is deliberately non-terminating so inventory can preserve every
    # other dataset. Assessment scoring has a stricter contract: shaping that failed source into
    # an empty array can fabricate a Pass. Several raw-only child/API datasets cannot be rebuilt
    # by the typed query pack, so fail closed instead of pretending a partial fallback recovered
    # the evidence. Inventory-only rendering retains the health record and remains network-free.
    $rawCollectionHealth = @(
        if ($rawInventory -and $rawInventory.PSObject.Properties['CollectionHealth']) {
            $rawInventory.CollectionHealth | Where-Object { $null -ne $_ }
        }
    )
    $selectedNetworkKeys = @(
        $selectedKeys | Where-Object {
            $q.ContainsKey($_) -and [string]$q[$_] -match '(?i)^\s*networkresources\b'
        }
    )
    $assessmentBlockingDatasets = @{
        'Subscriptions and Resource Groups'   = ($selectedKeys -contains 'subscriptions')
        'Resources'                           = (@($selectedKeys).Count -gt 0)
        'Network Resources'                   = ($selectedNetworkKeys.Count -gt 0)
        'Backup Items'                        = ($selectedKeys -contains 'backupProtectedItems')
        'Virtual Desktop'                     = [bool]@($selectedKeys | Where-Object { $_ -in @('avdHostPools', 'avdSessionHosts', 'avdScalingPlans') }).Count
        'Update Manager: Assessments'          = ($selectedKeys -contains 'patchAssessments')
        'Update Manager: Installations'        = ($selectedKeys -contains 'patchInstallations')
    }
    function Test-ScoutRawHealthAppliesToAssessment {
        param($Health)

        if ($null -eq $Health -or -not $Health.PSObject.Properties['Dataset']) { return $false }

        # ARM-child health is intentionally granular: a denial can belong to one parent (for
        # example one Key Vault) while every ARG table and every other vault still succeeds.
        # Treating that row as a failure of the broad Resources dataset aborts every selected
        # assessment. Keep the health record so rules that consume that child dataset can close
        # their availability gate, but do not promote it to a whole-estate source failure.
        $source = if ($Health.PSObject.Properties['Source']) { [string]$Health.Source } else { '' }
        $sourceDataset = if ($Health.PSObject.Properties['SourceDataset']) { [string]$Health.SourceDataset } else { '' }
        if ($source -eq 'ARM Child' -and -not [string]::IsNullOrWhiteSpace($sourceDataset)) {
            return $false
        }

        $dataset = [string]$Health.Dataset
        if (-not $assessmentBlockingDatasets.ContainsKey($dataset) -or -not [bool]$assessmentBlockingDatasets[$dataset]) {
            return $false
        }

        $collectorsProperty = $Health.PSObject.Properties['Collectors']
        $affectedCollectors = @(
            if ($collectorsProperty) {
                $collectorsProperty.Value | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }
            }
        )
        if ($affectedCollectors.Count -eq 0 -or $runAllCategories) { return $true }

        return [bool]@(
            $affectedCollectors | Where-Object {
                $collectorCategory = ([string]$_ -split '/', 2)[0]
                $Categories -contains $collectorCategory
            }
        ).Count
    }
    $blockingRawHealth = @(
        $rawCollectionHealth |
            Where-Object {
                (Test-ScoutRawHealthAppliesToAssessment -Health $_) -and
                $_.PSObject.Properties['Status'] -and
                [string]$_.Status -in @('Unavailable', 'Failed')
            }
    )
    if ($blockingRawHealth.Count -gt 0 -and -not $OfflineFromInventory) {
        $message = (
            'Invoke-Collect: assessment scoring stopped because required inventory datasets are unavailable ({0}). ' +
            'Rerun after restoring access or Azure service health.'
        ) -f (@($blockingRawHealth | ForEach-Object Dataset | Sort-Object -Unique) -join ', ')
        $sourceException = [System.InvalidOperationException]::new($message)
        $sourceException.Data['AzureScoutFailureKind'] = 'AssessmentSourceUnavailable'
        throw $sourceException
    }

    # ---- governance, collected once by the raw pass (AB#6779) ---------------------------------
    # Role assignments, policy assignments, resource locks and budgets used to be collected by
    # Import-Governance, which ran AFTER this function and threw the rows away as soon as the
    # rules had read them -- no collector rendered them, so no worksheet could answer "who has
    # Owner". Get-ScoutRawInventory now collects them (so the four new inventory collectors have
    # something to render) and hands them up here; Import-Governance skips whatever it finds
    # already populated below. The queries MOVED; none was added.
    #
    # Empty when no raw pass ran at all (-Source TypedQueries), in which case Import-Governance
    # collects them exactly as it always did.
    #
    # The Azure RBAC schedules (PIM eligibility and role assignment schedules) ride on the same
    # raw-pass object. They used to be read there and then discarded: this function wrote
    # `pimEligibility = @()` and Import-Governance wrote `pimEligibilityAvailable = $false`, so
    # every PIM rule read NotAssessed on every run. `rbacSchedulesRead` records that the collect
    # pass already asked Azure, so Import-Governance does not ask a second time (and the typed
    # path, which has no raw pass, is the one place it still has to).
    $rbacNotRead = 'The Azure RBAC schedule reads run in the inventory pass or the Governance ingest; neither supplied them to this collect.'
    # Issue #104: the four datasets' availability. $true only when EVERY read answered (Get-ScoutGovernanceDataset); a
    # collect with no raw pass says "not read", which is false, and Import-Governance then reads them itself.
    $governanceNotRead = 'This dataset was not read in this collect: no collection pass supplied it.'
    $rawGovernance = [pscustomobject]@{
        roleAssignmentsAvailable = $false; roleAssignmentsReason = $governanceNotRead
        policyAssignmentsAvailable = $false; policyAssignmentsReason = $governanceNotRead
        budgetsAvailable = $false; budgetsReason = $governanceNotRead
        resourceLocksAvailable = $false; resourceLocksReason = $governanceNotRead
        governanceRead = $false; completeness = @()
        roleAssignments = @(); policyAssignments = @(); budgets = @(); resourceLocks = @()
        pimEligibility = @(); pimEligibilityAvailable = $false; pimEligibilityReason = $rbacNotRead
        roleAssignmentSchedules = @(); roleAssignmentSchedulesMeasured = $false; roleAssignmentSchedulesReason = $rbacNotRead
        privilegedAccessMeasured = $false; rbacSchedulesRead = $false
    }
    if ($rawInventory -and $rawInventory.PSObject.Properties['Governance'] -and $rawInventory.Governance) {
        $governanceSource = $rawInventory.Governance
        foreach ($key in @('roleAssignments', 'policyAssignments', 'budgets', 'resourceLocks', 'pimEligibility', 'roleAssignmentSchedules')) {
            if ($governanceSource.PSObject.Properties[$key]) {
                $rawGovernance.$key = @($governanceSource.$key | Where-Object { $_ })
            }
        }
        # Issue #104: the four availability flags, trusted only when the dataset says it ASKED (a stubbed or older
        # dataset has none of them, and that is "not read", which stays false). `governanceRead` tells
        # Import-Governance to reuse these rows and flags instead of re-reading.
        if ($governanceSource.PSObject.Properties['policyAssignmentsAvailable']) {
            $rawGovernance.governanceRead = $true
            foreach ($flag in @('roleAssignmentsAvailable', 'policyAssignmentsAvailable', 'budgetsAvailable', 'resourceLocksAvailable')) {
                if ($governanceSource.PSObject.Properties[$flag]) { $rawGovernance.$flag = [bool]$governanceSource.$flag }
            }
            foreach ($reason in @('roleAssignmentsReason', 'policyAssignmentsReason', 'budgetsReason', 'resourceLocksReason')) {
                if ($governanceSource.PSObject.Properties[$reason]) { $rawGovernance.$reason = $governanceSource.$reason }
            }
            if ($governanceSource.PSObject.Properties['completeness']) { $rawGovernance.completeness = @($governanceSource.completeness | Where-Object { $_ }) }
        }
        # The flags are only trusted when the dataset says it ASKED: an older or stubbed dataset
        # object has no `pimEligibilityAvailable` at all, and that is "not read", not "not available".
        if ($governanceSource.PSObject.Properties['pimEligibilityAvailable']) {
            $rawGovernance.rbacSchedulesRead = $true
            foreach ($flag in @('pimEligibilityAvailable', 'roleAssignmentSchedulesMeasured', 'privilegedAccessMeasured')) {
                if ($governanceSource.PSObject.Properties[$flag]) { $rawGovernance.$flag = [bool]$governanceSource.$flag }
            }
            foreach ($reason in @('pimEligibilityReason', 'roleAssignmentSchedulesReason')) {
                if ($governanceSource.PSObject.Properties[$reason]) { $rawGovernance.$reason = $governanceSource.$reason }
            }
        }
        Write-Verbose ('Invoke-Collect: governance came from the raw pass (AB#6779) -- roleAssignments={0} policyAssignments={1} budgets={2} resourceLocks={3} pimEligibility={4} (available={5}); Import-Governance will not re-query them.' -f `
                $rawGovernance.roleAssignments.Count, $rawGovernance.policyAssignments.Count,
                $rawGovernance.budgets.Count, $rawGovernance.resourceLocks.Count,
                $rawGovernance.pimEligibility.Count, $rawGovernance.pimEligibilityAvailable)
    }

    $inventoryShaped = @{}
    if ($rawInventory) {
        if (-not (Get-Command ConvertFrom-ScoutInventory -ErrorAction SilentlyContinue)) {
            . (Join-Path $PSScriptRoot 'ConvertFrom-ScoutInventory.ps1')
        }
        try {
            $invResources = if ($rawInventory.PSObject.Properties['Resources']) { $rawInventory.Resources } else { @() }
            $invContainers = if ($rawInventory.PSObject.Properties['ResourceContainers']) { $rawInventory.ResourceContainers } else { @() }
            $invOperations = if ($rawInventory.PSObject.Properties['SourceOperations']) { $rawInventory.SourceOperations } else { @() }
            $inventoryShaped = ConvertFrom-ScoutInventory -Resources $invResources -ResourceContainers $invContainers -SourceOperations $invOperations
            Write-Verbose "Invoke-Collect: shaping $($inventoryShaped.Keys.Count) queries from one collection pass (AB#5543/AB#5648); only 'sqlDefenderPricing' still goes to Resource Graph."
        }
        catch {
            # A narrower ARG retry cannot prove equivalence to the collected evidence.
            # Keep raw evidence available for the inventory report, but never score it as
            # though normalization succeeded.
            if ($OfflineFromInventory) {
                $rawCollectionHealth += [pscustomobject]@{ Dataset='AssessmentNormalization'; Status='Failed'; Source='Inventory shaping'; Reason=$_.Exception.Message }
                Write-Warning "Assessment normalization failed; the inventory report retains raw collector evidence: $($_.Exception.Message)"
                $inventoryShaped = @{}
            }
            else {
                $sourceException = [InvalidOperationException]::new("Invoke-Collect: assessment scoring stopped because inventory normalization failed. Raw evidence must be retained; no ARG substitution was performed. $($_.Exception.Message)", $_.Exception)
                $sourceException.Data['AzureScoutFailureKind'] = 'AssessmentSourceUnavailable'
                throw $sourceException
            }
        }
    }

    # Always collect `subscriptions` first, regardless of hashtable enumeration
    # order, so its subscription-id list is available for the AB#397 per-subscription
    # fallback used by every OTHER query below.
    $subscriptionIds = @()
    if ($selectedKeys -contains 'subscriptions' -and $inventoryShaped.ContainsKey('subscriptions')) {
        $r['subscriptions'] = @($inventoryShaped['subscriptions'])
        $subscriptionIds = @($r['subscriptions'] | ForEach-Object {
                if ($_ -and $_.PSObject.Properties['id']) { $_.id }
            } | Where-Object { $_ })
    }
    elseif ($selectedKeys -contains 'subscriptions' -and $OfflineFromInventory) {
        $r['subscriptions'] = @()
    }
    elseif ($selectedKeys -contains 'subscriptions') {
        try {
            $r['subscriptions'] = Invoke-Arg -Query $q['subscriptions']
            $subscriptionIds = @($r['subscriptions'] | ForEach-Object {
                    if ($_ -and $_.PSObject.Properties['id']) { $_.id }
                } | Where-Object { $_ })
        }
        catch {
            Write-Warning "Invoke-Collect: query 'subscriptions' failed: $_ — the per-subscription retry (AB#397) is unavailable for the rest of this run because the subscription list itself could not be collected."
            Add-ScoutQueryFailure -Key 'subscriptions' -Asked 1 -Failed 1 -Scope 'query scope(s)'
            $r['subscriptions'] = @()
        }
    }

    $progressAvailable = [bool](Get-Command Write-ScoutProgress -ErrorAction SilentlyContinue)
    $remainingKeys = @($q.Keys | Where-Object { $_ -ne 'subscriptions' })
    $queryIndex = 0
    foreach ($k in $remainingKeys) {
        $queryIndex++
        if ($selectedKeys -notcontains $k) { $r[$k] = @(); continue }
        # AB#5543 — already satisfied from the inventory pass; do not query Azure again.
        if ($inventoryShaped.ContainsKey($k)) { $r[$k] = @($inventoryShaped[$k]); continue }
        if ($OfflineFromInventory) { $r[$k] = @(); continue }
        if ($progressAvailable) {
            $pct = if (@($remainingKeys).Count -gt 0) { [Math]::Min(100, [Math]::Round(($queryIndex / @($remainingKeys).Count) * 100)) } else { -1 }
            try { Write-ScoutProgress -Activity 'Scout Collect' -Status "Querying: $k" -PercentComplete $pct -Id 1 }
            catch { Write-Verbose "Invoke-Collect: Write-ScoutProgress failed, continuing without progress UX: $_" }
        }
        $r[$k] = Invoke-CollectQuery -Key $k -Query $q[$k] -SubscriptionIds $subscriptionIds
    }
    if ($progressAvailable) {
        try { Write-ScoutProgress -Activity 'Scout Collect' -Id 1 -Completed }
        catch { Write-Verbose "Invoke-Collect: Write-ScoutProgress completion call failed: $_" }
    }

    # AB#6803 (Feature AB#6747, Epic AB#6454) — `arcSites` and
    # `azureLocalVirtualMachineInstances` have NO `$q` entry above and never can: both are ARM
    # REST datasets Resource Graph does not index (AB#6801/AB#6802), so there is no KQL that
    # could produce them under `-Source TypedQueries`. They exist ONLY when
    # `-IncludeAzureLocalArm` asked `Get-ScoutRawInventory` to collect them and
    # `ConvertFrom-ScoutInventory` shaped rows out of the result; every other path (including a
    # normal default collect with the switch unset) leaves them as the empty array assigned here,
    # which is the correct, honest answer -- "not asked", not "asked and found none". Assigned
    # explicitly, outside the `$q.Keys` loop above, because a hashtable key with no `$q` entry is
    # never visited by that loop and `$r.arcSites` would otherwise be an access to a key that was
    # never set.
    $r['arcSites'] = @(if ($inventoryShaped.ContainsKey('arcSites')) { $inventoryShaped['arcSites'] })
    $r['azureLocalVirtualMachineInstances'] = @(if ($inventoryShaped.ContainsKey('azureLocalVirtualMachineInstances')) { $inventoryShaped['azureLocalVirtualMachineInstances'] })

    # AB#6896. `recoveryVaults` is the SAME case and was missed: AB#6895 taught
    # ConvertFrom-ScoutInventory to shape Recovery Services vaults out of the raw `resources`
    # rows, but gave it no `$q` entry (there is no typed KQL for it) -- so the copy loop above,
    # which walks `$q.Keys` and nothing else, never visited the key and the shaped vaults were
    # dropped on the floor. The AB#6895 fix was therefore a no-op in production: vaults still
    # reported zero on every run while `backupProtectedItems` returned rows, which is the
    # vanishing-parent class (AB#6845) it was supposed to close.
    # `Collect.ShapedDatasetsReachTheResult.Tests.ps1` now fails if any shaped dataset is left
    # without a `$q` entry and without an explicit copy here, so the next one cannot go unnoticed.
    $r['recoveryVaults'] = @(if ($inventoryShaped.ContainsKey('recoveryVaults')) { $inventoryShaped['recoveryVaults'] })
    # Issue #104. Every swept dataset carries `<name>Complete` ($true only when every parent's read answered) and
    # `<name>Reason` (counts of what did not) beside its `<name>Measured`; ConvertFrom-ScoutInventory shapes them from
    # the source operations. When no pass supplied the dataset the flag is $false and the reason says so.
    # Word for word what ConvertFrom-ScoutInventory writes when a pass ran but made no request for the dataset, so the typed
    # path and the inverted path produce the same collect.json (tests/Collect.SinglePassInversion pins that).
    $notReadReason = 'This dataset was not read in this run: no request was made for it (the sweep did not run, or there was nothing of that kind to read).'
    # One record per sweep dataset (parents asked / answered / failed). Turned into collection-health rows below.
    $r['sweepCompleteness'] = @(if ($inventoryShaped.ContainsKey('sweepCompleteness')) { $inventoryShaped['sweepCompleteness'] })
    # REST-fed per-subscription datasets: same contract, one parent per subscription.
    $r['advisorScoresComplete'] = [bool]($inventoryShaped.ContainsKey('advisorScoresComplete') -and $inventoryShaped['advisorScoresComplete'])
    $r['advisorScoresReason'] = if ($inventoryShaped.ContainsKey('advisorScoresReason')) { $inventoryShaped['advisorScoresReason'] } else { $notReadReason }
    $r['arcSitesComplete'] = [bool]($inventoryShaped.ContainsKey('arcSitesComplete') -and $inventoryShaped['arcSitesComplete'])
    $r['arcSitesReason'] = if ($inventoryShaped.ContainsKey('arcSitesReason')) { $inventoryShaped['arcSitesReason'] } else { $notReadReason }
    $r['policyDefinitionsComplete'] = [bool]($inventoryShaped.ContainsKey('policyDefinitionsComplete') -and $inventoryShaped['policyDefinitionsComplete'])
    $r['policyDefinitionsReason'] = if ($inventoryShaped.ContainsKey('policyDefinitionsReason')) { $inventoryShaped['policyDefinitionsReason'] } else { $notReadReason }
    $r['policySetDefinitionsComplete'] = [bool]($inventoryShaped.ContainsKey('policySetDefinitionsComplete') -and $inventoryShaped['policySetDefinitionsComplete'])
    $r['policySetDefinitionsReason'] = if ($inventoryShaped.ContainsKey('policySetDefinitionsReason')) { $inventoryShaped['policySetDefinitionsReason'] } else { $notReadReason }
    # True only when the diagnostic-settings ARM sweep ran (there is no typed query for it).
    $r['diagnosticCoverageMeasured'] = [bool]($inventoryShaped.ContainsKey('diagnosticCoverageMeasured') -and $inventoryShaped['diagnosticCoverageMeasured'])
    $r['diagnosticCoverageComplete'] = [bool]($inventoryShaped.ContainsKey('diagnosticCoverageComplete') -and $inventoryShaped['diagnosticCoverageComplete'])
    $r['diagnosticCoverageReason'] = if ($inventoryShaped.ContainsKey('diagnosticCoverageReason')) { $inventoryShaped['diagnosticCoverageReason'] } else { $notReadReason }

    # AB#9300 phase 4, batch 2. Eight per-resource ARM GET datasets and their `...Measured` flags
    # -- the same situation as diagnosticCoverageMeasured and recoveryVaults: there is no typed
    # query (no KQL can produce them), so the `$q.Keys` copy loop above never visits them and each
    # needs its own explicit line, which tests/Collect.ShapedDatasetsReachTheResult.Tests.ps1
    # enforces. Empty / $false whenever the ARM-child sweep did not run (the typed-query path, or
    # a raw pass without it) -- "not asked", never "asked and found none" -- and a rule gates on
    # the flag to report NotAssessed.
    $r['blobServiceProperties'] = @(if ($inventoryShaped.ContainsKey('blobServiceProperties')) { $inventoryShaped['blobServiceProperties'] })
    $r['blobServicePropertiesMeasured'] = [bool]($inventoryShaped.ContainsKey('blobServicePropertiesMeasured') -and $inventoryShaped['blobServicePropertiesMeasured'])
    $r['blobServicePropertiesComplete'] = [bool]($inventoryShaped.ContainsKey('blobServicePropertiesComplete') -and $inventoryShaped['blobServicePropertiesComplete'])
    $r['blobServicePropertiesReason'] = if ($inventoryShaped.ContainsKey('blobServicePropertiesReason')) { $inventoryShaped['blobServicePropertiesReason'] } else { $notReadReason }
    $r['fileServiceProperties'] = @(if ($inventoryShaped.ContainsKey('fileServiceProperties')) { $inventoryShaped['fileServiceProperties'] })
    $r['fileServicePropertiesMeasured'] = [bool]($inventoryShaped.ContainsKey('fileServicePropertiesMeasured') -and $inventoryShaped['fileServicePropertiesMeasured'])
    $r['fileServicePropertiesComplete'] = [bool]($inventoryShaped.ContainsKey('fileServicePropertiesComplete') -and $inventoryShaped['fileServicePropertiesComplete'])
    $r['fileServicePropertiesReason'] = if ($inventoryShaped.ContainsKey('fileServicePropertiesReason')) { $inventoryShaped['fileServicePropertiesReason'] } else { $notReadReason }
    $r['sqlServerAuditing'] = @(if ($inventoryShaped.ContainsKey('sqlServerAuditing')) { $inventoryShaped['sqlServerAuditing'] })
    $r['sqlServerAuditingMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlServerAuditingMeasured') -and $inventoryShaped['sqlServerAuditingMeasured'])
    $r['sqlServerAuditingComplete'] = [bool]($inventoryShaped.ContainsKey('sqlServerAuditingComplete') -and $inventoryShaped['sqlServerAuditingComplete'])
    $r['sqlServerAuditingReason'] = if ($inventoryShaped.ContainsKey('sqlServerAuditingReason')) { $inventoryShaped['sqlServerAuditingReason'] } else { $notReadReason }
    $r['sqlFailoverGroups'] = @(if ($inventoryShaped.ContainsKey('sqlFailoverGroups')) { $inventoryShaped['sqlFailoverGroups'] })
    $r['sqlFailoverGroupsMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlFailoverGroupsMeasured') -and $inventoryShaped['sqlFailoverGroupsMeasured'])
    $r['sqlFailoverGroupsComplete'] = [bool]($inventoryShaped.ContainsKey('sqlFailoverGroupsComplete') -and $inventoryShaped['sqlFailoverGroupsComplete'])
    $r['sqlFailoverGroupsReason'] = if ($inventoryShaped.ContainsKey('sqlFailoverGroupsReason')) { $inventoryShaped['sqlFailoverGroupsReason'] } else { $notReadReason }
    $r['webAppConfig'] = @(if ($inventoryShaped.ContainsKey('webAppConfig')) { $inventoryShaped['webAppConfig'] })
    $r['webAppConfigMeasured'] = [bool]($inventoryShaped.ContainsKey('webAppConfigMeasured') -and $inventoryShaped['webAppConfigMeasured'])
    $r['webAppConfigComplete'] = [bool]($inventoryShaped.ContainsKey('webAppConfigComplete') -and $inventoryShaped['webAppConfigComplete'])
    $r['webAppConfigReason'] = if ($inventoryShaped.ContainsKey('webAppConfigReason')) { $inventoryShaped['webAppConfigReason'] } else { $notReadReason }
    $r['webAppBasicAuth'] = @(if ($inventoryShaped.ContainsKey('webAppBasicAuth')) { $inventoryShaped['webAppBasicAuth'] })
    $r['webAppBasicAuthMeasured'] = [bool]($inventoryShaped.ContainsKey('webAppBasicAuthMeasured') -and $inventoryShaped['webAppBasicAuthMeasured'])
    $r['webAppBasicAuthComplete'] = [bool]($inventoryShaped.ContainsKey('webAppBasicAuthComplete') -and $inventoryShaped['webAppBasicAuthComplete'])
    $r['webAppBasicAuthReason'] = if ($inventoryShaped.ContainsKey('webAppBasicAuthReason')) { $inventoryShaped['webAppBasicAuthReason'] } else { $notReadReason }
    $r['eventHubGeoDr'] = @(if ($inventoryShaped.ContainsKey('eventHubGeoDr')) { $inventoryShaped['eventHubGeoDr'] })
    $r['eventHubGeoDrMeasured'] = [bool]($inventoryShaped.ContainsKey('eventHubGeoDrMeasured') -and $inventoryShaped['eventHubGeoDrMeasured'])
    $r['eventHubGeoDrComplete'] = [bool]($inventoryShaped.ContainsKey('eventHubGeoDrComplete') -and $inventoryShaped['eventHubGeoDrComplete'])
    $r['eventHubGeoDrReason'] = if ($inventoryShaped.ContainsKey('eventHubGeoDrReason')) { $inventoryShaped['eventHubGeoDrReason'] } else { $notReadReason }
    $r['redisEnterpriseDatabases'] = @(if ($inventoryShaped.ContainsKey('redisEnterpriseDatabases')) { $inventoryShaped['redisEnterpriseDatabases'] })
    $r['redisEnterpriseDatabasesMeasured'] = [bool]($inventoryShaped.ContainsKey('redisEnterpriseDatabasesMeasured') -and $inventoryShaped['redisEnterpriseDatabasesMeasured'])
    $r['redisEnterpriseDatabasesComplete'] = [bool]($inventoryShaped.ContainsKey('redisEnterpriseDatabasesComplete') -and $inventoryShaped['redisEnterpriseDatabasesComplete'])
    $r['redisEnterpriseDatabasesReason'] = if ($inventoryShaped.ContainsKey('redisEnterpriseDatabasesReason')) { $inventoryShaped['redisEnterpriseDatabasesReason'] } else { $notReadReason }

    # AB#9300 (depth wiring). Storage lifecycle management policies -- the same situation: no KQL can
    # produce them (one ARM GET per blob-capable storage account), so an explicit copy and a Measured flag.
    $r['lifecyclePolicies'] = @(if ($inventoryShaped.ContainsKey('lifecyclePolicies')) { $inventoryShaped['lifecyclePolicies'] })
    $r['lifecyclePoliciesMeasured'] = [bool]($inventoryShaped.ContainsKey('lifecyclePoliciesMeasured') -and $inventoryShaped['lifecyclePoliciesMeasured'])
    $r['lifecyclePoliciesComplete'] = [bool]($inventoryShaped.ContainsKey('lifecyclePoliciesComplete') -and $inventoryShaped['lifecyclePoliciesComplete'])
    $r['lifecyclePoliciesReason'] = if ($inventoryShaped.ContainsKey('lifecyclePoliciesReason')) { $inventoryShaped['lifecyclePoliciesReason'] } else { $notReadReason }

    # AB#9300, 3.18.19. The thirteen Azure VMware Solution private-cloud child datasets and their
    # `...Measured` flags -- the same situation again: ARM REST reads Resource Graph cannot supply, so
    # no typed query and an explicit copy each. They land in `domains.avs` below. Empty / $false
    # whenever the ARM-child sweep did not run, and always when no private cloud exists (the sweep
    # makes no request then).
    # Written out key by key, not looped: tests/Collect.ShapedDatasetsReachTheResult.Tests.ps1 finds
    # the copies by scanning for `$r['name'] =`, which is how it catches a shaped dataset nobody wired up.
    $r['avsClusters'] = @(if ($inventoryShaped.ContainsKey('avsClusters')) { $inventoryShaped['avsClusters'] })
    $r['avsClustersMeasured'] = [bool]($inventoryShaped.ContainsKey('avsClustersMeasured') -and $inventoryShaped['avsClustersMeasured'])
    $r['avsClustersComplete'] = [bool]($inventoryShaped.ContainsKey('avsClustersComplete') -and $inventoryShaped['avsClustersComplete'])
    $r['avsClustersReason'] = if ($inventoryShaped.ContainsKey('avsClustersReason')) { $inventoryShaped['avsClustersReason'] } else { $notReadReason }
    $r['avsDatastores'] = @(if ($inventoryShaped.ContainsKey('avsDatastores')) { $inventoryShaped['avsDatastores'] })
    $r['avsDatastoresMeasured'] = [bool]($inventoryShaped.ContainsKey('avsDatastoresMeasured') -and $inventoryShaped['avsDatastoresMeasured'])
    $r['avsDatastoresComplete'] = [bool]($inventoryShaped.ContainsKey('avsDatastoresComplete') -and $inventoryShaped['avsDatastoresComplete'])
    $r['avsDatastoresReason'] = if ($inventoryShaped.ContainsKey('avsDatastoresReason')) { $inventoryShaped['avsDatastoresReason'] } else { $notReadReason }
    $r['avsPlacementPolicies'] = @(if ($inventoryShaped.ContainsKey('avsPlacementPolicies')) { $inventoryShaped['avsPlacementPolicies'] })
    $r['avsPlacementPoliciesMeasured'] = [bool]($inventoryShaped.ContainsKey('avsPlacementPoliciesMeasured') -and $inventoryShaped['avsPlacementPoliciesMeasured'])
    $r['avsPlacementPoliciesComplete'] = [bool]($inventoryShaped.ContainsKey('avsPlacementPoliciesComplete') -and $inventoryShaped['avsPlacementPoliciesComplete'])
    $r['avsPlacementPoliciesReason'] = if ($inventoryShaped.ContainsKey('avsPlacementPoliciesReason')) { $inventoryShaped['avsPlacementPoliciesReason'] } else { $notReadReason }
    $r['avsAddons'] = @(if ($inventoryShaped.ContainsKey('avsAddons')) { $inventoryShaped['avsAddons'] })
    $r['avsAddonsMeasured'] = [bool]($inventoryShaped.ContainsKey('avsAddonsMeasured') -and $inventoryShaped['avsAddonsMeasured'])
    $r['avsAddonsComplete'] = [bool]($inventoryShaped.ContainsKey('avsAddonsComplete') -and $inventoryShaped['avsAddonsComplete'])
    $r['avsAddonsReason'] = if ($inventoryShaped.ContainsKey('avsAddonsReason')) { $inventoryShaped['avsAddonsReason'] } else { $notReadReason }
    $r['avsGlobalReachConnections'] = @(if ($inventoryShaped.ContainsKey('avsGlobalReachConnections')) { $inventoryShaped['avsGlobalReachConnections'] })
    $r['avsGlobalReachConnectionsMeasured'] = [bool]($inventoryShaped.ContainsKey('avsGlobalReachConnectionsMeasured') -and $inventoryShaped['avsGlobalReachConnectionsMeasured'])
    $r['avsGlobalReachConnectionsComplete'] = [bool]($inventoryShaped.ContainsKey('avsGlobalReachConnectionsComplete') -and $inventoryShaped['avsGlobalReachConnectionsComplete'])
    $r['avsGlobalReachConnectionsReason'] = if ($inventoryShaped.ContainsKey('avsGlobalReachConnectionsReason')) { $inventoryShaped['avsGlobalReachConnectionsReason'] } else { $notReadReason }
    $r['avsAuthorizations'] = @(if ($inventoryShaped.ContainsKey('avsAuthorizations')) { $inventoryShaped['avsAuthorizations'] })
    $r['avsAuthorizationsMeasured'] = [bool]($inventoryShaped.ContainsKey('avsAuthorizationsMeasured') -and $inventoryShaped['avsAuthorizationsMeasured'])
    $r['avsAuthorizationsComplete'] = [bool]($inventoryShaped.ContainsKey('avsAuthorizationsComplete') -and $inventoryShaped['avsAuthorizationsComplete'])
    $r['avsAuthorizationsReason'] = if ($inventoryShaped.ContainsKey('avsAuthorizationsReason')) { $inventoryShaped['avsAuthorizationsReason'] } else { $notReadReason }
    $r['avsCloudLinks'] = @(if ($inventoryShaped.ContainsKey('avsCloudLinks')) { $inventoryShaped['avsCloudLinks'] })
    $r['avsCloudLinksMeasured'] = [bool]($inventoryShaped.ContainsKey('avsCloudLinksMeasured') -and $inventoryShaped['avsCloudLinksMeasured'])
    $r['avsCloudLinksComplete'] = [bool]($inventoryShaped.ContainsKey('avsCloudLinksComplete') -and $inventoryShaped['avsCloudLinksComplete'])
    $r['avsCloudLinksReason'] = if ($inventoryShaped.ContainsKey('avsCloudLinksReason')) { $inventoryShaped['avsCloudLinksReason'] } else { $notReadReason }
    $r['avsSegments'] = @(if ($inventoryShaped.ContainsKey('avsSegments')) { $inventoryShaped['avsSegments'] })
    $r['avsSegmentsMeasured'] = [bool]($inventoryShaped.ContainsKey('avsSegmentsMeasured') -and $inventoryShaped['avsSegmentsMeasured'])
    $r['avsSegmentsComplete'] = [bool]($inventoryShaped.ContainsKey('avsSegmentsComplete') -and $inventoryShaped['avsSegmentsComplete'])
    $r['avsSegmentsReason'] = if ($inventoryShaped.ContainsKey('avsSegmentsReason')) { $inventoryShaped['avsSegmentsReason'] } else { $notReadReason }
    $r['avsDhcpConfigurations'] = @(if ($inventoryShaped.ContainsKey('avsDhcpConfigurations')) { $inventoryShaped['avsDhcpConfigurations'] })
    $r['avsDhcpConfigurationsMeasured'] = [bool]($inventoryShaped.ContainsKey('avsDhcpConfigurationsMeasured') -and $inventoryShaped['avsDhcpConfigurationsMeasured'])
    $r['avsDhcpConfigurationsComplete'] = [bool]($inventoryShaped.ContainsKey('avsDhcpConfigurationsComplete') -and $inventoryShaped['avsDhcpConfigurationsComplete'])
    $r['avsDhcpConfigurationsReason'] = if ($inventoryShaped.ContainsKey('avsDhcpConfigurationsReason')) { $inventoryShaped['avsDhcpConfigurationsReason'] } else { $notReadReason }
    $r['avsDnsServices'] = @(if ($inventoryShaped.ContainsKey('avsDnsServices')) { $inventoryShaped['avsDnsServices'] })
    $r['avsDnsServicesMeasured'] = [bool]($inventoryShaped.ContainsKey('avsDnsServicesMeasured') -and $inventoryShaped['avsDnsServicesMeasured'])
    $r['avsDnsServicesComplete'] = [bool]($inventoryShaped.ContainsKey('avsDnsServicesComplete') -and $inventoryShaped['avsDnsServicesComplete'])
    $r['avsDnsServicesReason'] = if ($inventoryShaped.ContainsKey('avsDnsServicesReason')) { $inventoryShaped['avsDnsServicesReason'] } else { $notReadReason }
    $r['avsGateways'] = @(if ($inventoryShaped.ContainsKey('avsGateways')) { $inventoryShaped['avsGateways'] })
    $r['avsGatewaysMeasured'] = [bool]($inventoryShaped.ContainsKey('avsGatewaysMeasured') -and $inventoryShaped['avsGatewaysMeasured'])
    $r['avsGatewaysComplete'] = [bool]($inventoryShaped.ContainsKey('avsGatewaysComplete') -and $inventoryShaped['avsGatewaysComplete'])
    $r['avsGatewaysReason'] = if ($inventoryShaped.ContainsKey('avsGatewaysReason')) { $inventoryShaped['avsGatewaysReason'] } else { $notReadReason }
    $r['avsIscsiPaths'] = @(if ($inventoryShaped.ContainsKey('avsIscsiPaths')) { $inventoryShaped['avsIscsiPaths'] })
    $r['avsIscsiPathsMeasured'] = [bool]($inventoryShaped.ContainsKey('avsIscsiPathsMeasured') -and $inventoryShaped['avsIscsiPathsMeasured'])
    $r['avsIscsiPathsComplete'] = [bool]($inventoryShaped.ContainsKey('avsIscsiPathsComplete') -and $inventoryShaped['avsIscsiPathsComplete'])
    $r['avsIscsiPathsReason'] = if ($inventoryShaped.ContainsKey('avsIscsiPathsReason')) { $inventoryShaped['avsIscsiPathsReason'] } else { $notReadReason }
    $r['avsMaintenances'] = @(if ($inventoryShaped.ContainsKey('avsMaintenances')) { $inventoryShaped['avsMaintenances'] })
    $r['avsMaintenancesMeasured'] = [bool]($inventoryShaped.ContainsKey('avsMaintenancesMeasured') -and $inventoryShaped['avsMaintenancesMeasured'])
    $r['avsMaintenancesComplete'] = [bool]($inventoryShaped.ContainsKey('avsMaintenancesComplete') -and $inventoryShaped['avsMaintenancesComplete'])
    $r['avsMaintenancesReason'] = if ($inventoryShaped.ContainsKey('avsMaintenancesReason')) { $inventoryShaped['avsMaintenancesReason'] } else { $notReadReason }

    # AB#9300, 3.18.20. The twenty-six depth datasets and their `...Measured` flags (Front Door, SQL database and
    # server policies, Azure Local cluster updates, security and Arc settings, Event Hubs and Service Bus access
    # and entities, App Service authentication, API Management) -- the same situation as the AVS block above:
    # ARM REST reads Resource Graph cannot supply, so no typed query and an explicit copy each. Empty / $false
    # whenever the ARM-child sweep did not run, and always when no parent of the type exists (the sweep makes no
    # request then). Written out key by key, not looped, for the reason given above.
    $r['afdOriginGroups'] = @(if ($inventoryShaped.ContainsKey('afdOriginGroups')) { $inventoryShaped['afdOriginGroups'] })
    $r['afdOriginGroupsMeasured'] = [bool]($inventoryShaped.ContainsKey('afdOriginGroupsMeasured') -and $inventoryShaped['afdOriginGroupsMeasured'])
    $r['afdOriginGroupsComplete'] = [bool]($inventoryShaped.ContainsKey('afdOriginGroupsComplete') -and $inventoryShaped['afdOriginGroupsComplete'])
    $r['afdOriginGroupsReason'] = if ($inventoryShaped.ContainsKey('afdOriginGroupsReason')) { $inventoryShaped['afdOriginGroupsReason'] } else { $notReadReason }
    $r['afdOrigins'] = @(if ($inventoryShaped.ContainsKey('afdOrigins')) { $inventoryShaped['afdOrigins'] })
    $r['afdOriginsMeasured'] = [bool]($inventoryShaped.ContainsKey('afdOriginsMeasured') -and $inventoryShaped['afdOriginsMeasured'])
    $r['afdOriginsComplete'] = [bool]($inventoryShaped.ContainsKey('afdOriginsComplete') -and $inventoryShaped['afdOriginsComplete'])
    $r['afdOriginsReason'] = if ($inventoryShaped.ContainsKey('afdOriginsReason')) { $inventoryShaped['afdOriginsReason'] } else { $notReadReason }
    $r['afdEndpoints'] = @(if ($inventoryShaped.ContainsKey('afdEndpoints')) { $inventoryShaped['afdEndpoints'] })
    $r['afdEndpointsMeasured'] = [bool]($inventoryShaped.ContainsKey('afdEndpointsMeasured') -and $inventoryShaped['afdEndpointsMeasured'])
    $r['afdEndpointsComplete'] = [bool]($inventoryShaped.ContainsKey('afdEndpointsComplete') -and $inventoryShaped['afdEndpointsComplete'])
    $r['afdEndpointsReason'] = if ($inventoryShaped.ContainsKey('afdEndpointsReason')) { $inventoryShaped['afdEndpointsReason'] } else { $notReadReason }
    $r['afdRoutes'] = @(if ($inventoryShaped.ContainsKey('afdRoutes')) { $inventoryShaped['afdRoutes'] })
    $r['afdRoutesMeasured'] = [bool]($inventoryShaped.ContainsKey('afdRoutesMeasured') -and $inventoryShaped['afdRoutesMeasured'])
    $r['afdRoutesComplete'] = [bool]($inventoryShaped.ContainsKey('afdRoutesComplete') -and $inventoryShaped['afdRoutesComplete'])
    $r['afdRoutesReason'] = if ($inventoryShaped.ContainsKey('afdRoutesReason')) { $inventoryShaped['afdRoutesReason'] } else { $notReadReason }
    $r['afdCustomDomains'] = @(if ($inventoryShaped.ContainsKey('afdCustomDomains')) { $inventoryShaped['afdCustomDomains'] })
    $r['afdCustomDomainsMeasured'] = [bool]($inventoryShaped.ContainsKey('afdCustomDomainsMeasured') -and $inventoryShaped['afdCustomDomainsMeasured'])
    $r['afdCustomDomainsComplete'] = [bool]($inventoryShaped.ContainsKey('afdCustomDomainsComplete') -and $inventoryShaped['afdCustomDomainsComplete'])
    $r['afdCustomDomainsReason'] = if ($inventoryShaped.ContainsKey('afdCustomDomainsReason')) { $inventoryShaped['afdCustomDomainsReason'] } else { $notReadReason }
    $r['afdSecurityPolicies'] = @(if ($inventoryShaped.ContainsKey('afdSecurityPolicies')) { $inventoryShaped['afdSecurityPolicies'] })
    $r['afdSecurityPoliciesMeasured'] = [bool]($inventoryShaped.ContainsKey('afdSecurityPoliciesMeasured') -and $inventoryShaped['afdSecurityPoliciesMeasured'])
    $r['afdSecurityPoliciesComplete'] = [bool]($inventoryShaped.ContainsKey('afdSecurityPoliciesComplete') -and $inventoryShaped['afdSecurityPoliciesComplete'])
    $r['afdSecurityPoliciesReason'] = if ($inventoryShaped.ContainsKey('afdSecurityPoliciesReason')) { $inventoryShaped['afdSecurityPoliciesReason'] } else { $notReadReason }
    $r['sqlBackupShortTerm'] = @(if ($inventoryShaped.ContainsKey('sqlBackupShortTerm')) { $inventoryShaped['sqlBackupShortTerm'] })
    $r['sqlBackupShortTermMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlBackupShortTermMeasured') -and $inventoryShaped['sqlBackupShortTermMeasured'])
    $r['sqlBackupShortTermComplete'] = [bool]($inventoryShaped.ContainsKey('sqlBackupShortTermComplete') -and $inventoryShaped['sqlBackupShortTermComplete'])
    $r['sqlBackupShortTermReason'] = if ($inventoryShaped.ContainsKey('sqlBackupShortTermReason')) { $inventoryShaped['sqlBackupShortTermReason'] } else { $notReadReason }
    $r['sqlBackupLongTerm'] = @(if ($inventoryShaped.ContainsKey('sqlBackupLongTerm')) { $inventoryShaped['sqlBackupLongTerm'] })
    $r['sqlBackupLongTermMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlBackupLongTermMeasured') -and $inventoryShaped['sqlBackupLongTermMeasured'])
    $r['sqlBackupLongTermComplete'] = [bool]($inventoryShaped.ContainsKey('sqlBackupLongTermComplete') -and $inventoryShaped['sqlBackupLongTermComplete'])
    $r['sqlBackupLongTermReason'] = if ($inventoryShaped.ContainsKey('sqlBackupLongTermReason')) { $inventoryShaped['sqlBackupLongTermReason'] } else { $notReadReason }
    $r['sqlTde'] = @(if ($inventoryShaped.ContainsKey('sqlTde')) { $inventoryShaped['sqlTde'] })
    $r['sqlTdeMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlTdeMeasured') -and $inventoryShaped['sqlTdeMeasured'])
    $r['sqlTdeComplete'] = [bool]($inventoryShaped.ContainsKey('sqlTdeComplete') -and $inventoryShaped['sqlTdeComplete'])
    $r['sqlTdeReason'] = if ($inventoryShaped.ContainsKey('sqlTdeReason')) { $inventoryShaped['sqlTdeReason'] } else { $notReadReason }
    $r['sqlFirewallRules'] = @(if ($inventoryShaped.ContainsKey('sqlFirewallRules')) { $inventoryShaped['sqlFirewallRules'] })
    $r['sqlFirewallRulesMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlFirewallRulesMeasured') -and $inventoryShaped['sqlFirewallRulesMeasured'])
    $r['sqlFirewallRulesComplete'] = [bool]($inventoryShaped.ContainsKey('sqlFirewallRulesComplete') -and $inventoryShaped['sqlFirewallRulesComplete'])
    $r['sqlFirewallRulesReason'] = if ($inventoryShaped.ContainsKey('sqlFirewallRulesReason')) { $inventoryShaped['sqlFirewallRulesReason'] } else { $notReadReason }
    $r['sqlEncryptionProtector'] = @(if ($inventoryShaped.ContainsKey('sqlEncryptionProtector')) { $inventoryShaped['sqlEncryptionProtector'] })
    $r['sqlEncryptionProtectorMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlEncryptionProtectorMeasured') -and $inventoryShaped['sqlEncryptionProtectorMeasured'])
    $r['sqlEncryptionProtectorComplete'] = [bool]($inventoryShaped.ContainsKey('sqlEncryptionProtectorComplete') -and $inventoryShaped['sqlEncryptionProtectorComplete'])
    $r['sqlEncryptionProtectorReason'] = if ($inventoryShaped.ContainsKey('sqlEncryptionProtectorReason')) { $inventoryShaped['sqlEncryptionProtectorReason'] } else { $notReadReason }
    $r['sqlSecurityAlertPolicies'] = @(if ($inventoryShaped.ContainsKey('sqlSecurityAlertPolicies')) { $inventoryShaped['sqlSecurityAlertPolicies'] })
    $r['sqlSecurityAlertPoliciesMeasured'] = [bool]($inventoryShaped.ContainsKey('sqlSecurityAlertPoliciesMeasured') -and $inventoryShaped['sqlSecurityAlertPoliciesMeasured'])
    $r['sqlSecurityAlertPoliciesComplete'] = [bool]($inventoryShaped.ContainsKey('sqlSecurityAlertPoliciesComplete') -and $inventoryShaped['sqlSecurityAlertPoliciesComplete'])
    $r['sqlSecurityAlertPoliciesReason'] = if ($inventoryShaped.ContainsKey('sqlSecurityAlertPoliciesReason')) { $inventoryShaped['sqlSecurityAlertPoliciesReason'] } else { $notReadReason }
    $r['azureLocalUpdateSummaries'] = @(if ($inventoryShaped.ContainsKey('azureLocalUpdateSummaries')) { $inventoryShaped['azureLocalUpdateSummaries'] })
    $r['azureLocalUpdateSummariesMeasured'] = [bool]($inventoryShaped.ContainsKey('azureLocalUpdateSummariesMeasured') -and $inventoryShaped['azureLocalUpdateSummariesMeasured'])
    $r['azureLocalUpdateSummariesComplete'] = [bool]($inventoryShaped.ContainsKey('azureLocalUpdateSummariesComplete') -and $inventoryShaped['azureLocalUpdateSummariesComplete'])
    $r['azureLocalUpdateSummariesReason'] = if ($inventoryShaped.ContainsKey('azureLocalUpdateSummariesReason')) { $inventoryShaped['azureLocalUpdateSummariesReason'] } else { $notReadReason }
    $r['azureLocalSecuritySettings'] = @(if ($inventoryShaped.ContainsKey('azureLocalSecuritySettings')) { $inventoryShaped['azureLocalSecuritySettings'] })
    $r['azureLocalSecuritySettingsMeasured'] = [bool]($inventoryShaped.ContainsKey('azureLocalSecuritySettingsMeasured') -and $inventoryShaped['azureLocalSecuritySettingsMeasured'])
    $r['azureLocalSecuritySettingsComplete'] = [bool]($inventoryShaped.ContainsKey('azureLocalSecuritySettingsComplete') -and $inventoryShaped['azureLocalSecuritySettingsComplete'])
    $r['azureLocalSecuritySettingsReason'] = if ($inventoryShaped.ContainsKey('azureLocalSecuritySettingsReason')) { $inventoryShaped['azureLocalSecuritySettingsReason'] } else { $notReadReason }
    $r['azureLocalArcSettings'] = @(if ($inventoryShaped.ContainsKey('azureLocalArcSettings')) { $inventoryShaped['azureLocalArcSettings'] })
    $r['azureLocalArcSettingsMeasured'] = [bool]($inventoryShaped.ContainsKey('azureLocalArcSettingsMeasured') -and $inventoryShaped['azureLocalArcSettingsMeasured'])
    $r['azureLocalArcSettingsComplete'] = [bool]($inventoryShaped.ContainsKey('azureLocalArcSettingsComplete') -and $inventoryShaped['azureLocalArcSettingsComplete'])
    $r['azureLocalArcSettingsReason'] = if ($inventoryShaped.ContainsKey('azureLocalArcSettingsReason')) { $inventoryShaped['azureLocalArcSettingsReason'] } else { $notReadReason }
    $r['eventHubNetworkRuleSets'] = @(if ($inventoryShaped.ContainsKey('eventHubNetworkRuleSets')) { $inventoryShaped['eventHubNetworkRuleSets'] })
    $r['eventHubNetworkRuleSetsMeasured'] = [bool]($inventoryShaped.ContainsKey('eventHubNetworkRuleSetsMeasured') -and $inventoryShaped['eventHubNetworkRuleSetsMeasured'])
    $r['eventHubNetworkRuleSetsComplete'] = [bool]($inventoryShaped.ContainsKey('eventHubNetworkRuleSetsComplete') -and $inventoryShaped['eventHubNetworkRuleSetsComplete'])
    $r['eventHubNetworkRuleSetsReason'] = if ($inventoryShaped.ContainsKey('eventHubNetworkRuleSetsReason')) { $inventoryShaped['eventHubNetworkRuleSetsReason'] } else { $notReadReason }
    $r['eventHubAuthorization'] = @(if ($inventoryShaped.ContainsKey('eventHubAuthorization')) { $inventoryShaped['eventHubAuthorization'] })
    $r['eventHubAuthorizationMeasured'] = [bool]($inventoryShaped.ContainsKey('eventHubAuthorizationMeasured') -and $inventoryShaped['eventHubAuthorizationMeasured'])
    $r['eventHubAuthorizationComplete'] = [bool]($inventoryShaped.ContainsKey('eventHubAuthorizationComplete') -and $inventoryShaped['eventHubAuthorizationComplete'])
    $r['eventHubAuthorizationReason'] = if ($inventoryShaped.ContainsKey('eventHubAuthorizationReason')) { $inventoryShaped['eventHubAuthorizationReason'] } else { $notReadReason }
    $r['eventHubEntities'] = @(if ($inventoryShaped.ContainsKey('eventHubEntities')) { $inventoryShaped['eventHubEntities'] })
    $r['eventHubEntitiesMeasured'] = [bool]($inventoryShaped.ContainsKey('eventHubEntitiesMeasured') -and $inventoryShaped['eventHubEntitiesMeasured'])
    $r['eventHubEntitiesComplete'] = [bool]($inventoryShaped.ContainsKey('eventHubEntitiesComplete') -and $inventoryShaped['eventHubEntitiesComplete'])
    $r['eventHubEntitiesReason'] = if ($inventoryShaped.ContainsKey('eventHubEntitiesReason')) { $inventoryShaped['eventHubEntitiesReason'] } else { $notReadReason }
    $r['serviceBusNetworkRuleSets'] = @(if ($inventoryShaped.ContainsKey('serviceBusNetworkRuleSets')) { $inventoryShaped['serviceBusNetworkRuleSets'] })
    $r['serviceBusNetworkRuleSetsMeasured'] = [bool]($inventoryShaped.ContainsKey('serviceBusNetworkRuleSetsMeasured') -and $inventoryShaped['serviceBusNetworkRuleSetsMeasured'])
    $r['serviceBusNetworkRuleSetsComplete'] = [bool]($inventoryShaped.ContainsKey('serviceBusNetworkRuleSetsComplete') -and $inventoryShaped['serviceBusNetworkRuleSetsComplete'])
    $r['serviceBusNetworkRuleSetsReason'] = if ($inventoryShaped.ContainsKey('serviceBusNetworkRuleSetsReason')) { $inventoryShaped['serviceBusNetworkRuleSetsReason'] } else { $notReadReason }
    $r['serviceBusAuthorization'] = @(if ($inventoryShaped.ContainsKey('serviceBusAuthorization')) { $inventoryShaped['serviceBusAuthorization'] })
    $r['serviceBusAuthorizationMeasured'] = [bool]($inventoryShaped.ContainsKey('serviceBusAuthorizationMeasured') -and $inventoryShaped['serviceBusAuthorizationMeasured'])
    $r['serviceBusAuthorizationComplete'] = [bool]($inventoryShaped.ContainsKey('serviceBusAuthorizationComplete') -and $inventoryShaped['serviceBusAuthorizationComplete'])
    $r['serviceBusAuthorizationReason'] = if ($inventoryShaped.ContainsKey('serviceBusAuthorizationReason')) { $inventoryShaped['serviceBusAuthorizationReason'] } else { $notReadReason }
    $r['serviceBusQueues'] = @(if ($inventoryShaped.ContainsKey('serviceBusQueues')) { $inventoryShaped['serviceBusQueues'] })
    $r['serviceBusQueuesMeasured'] = [bool]($inventoryShaped.ContainsKey('serviceBusQueuesMeasured') -and $inventoryShaped['serviceBusQueuesMeasured'])
    $r['serviceBusQueuesComplete'] = [bool]($inventoryShaped.ContainsKey('serviceBusQueuesComplete') -and $inventoryShaped['serviceBusQueuesComplete'])
    $r['serviceBusQueuesReason'] = if ($inventoryShaped.ContainsKey('serviceBusQueuesReason')) { $inventoryShaped['serviceBusQueuesReason'] } else { $notReadReason }
    $r['serviceBusTopics'] = @(if ($inventoryShaped.ContainsKey('serviceBusTopics')) { $inventoryShaped['serviceBusTopics'] })
    $r['serviceBusTopicsMeasured'] = [bool]($inventoryShaped.ContainsKey('serviceBusTopicsMeasured') -and $inventoryShaped['serviceBusTopicsMeasured'])
    $r['serviceBusTopicsComplete'] = [bool]($inventoryShaped.ContainsKey('serviceBusTopicsComplete') -and $inventoryShaped['serviceBusTopicsComplete'])
    $r['serviceBusTopicsReason'] = if ($inventoryShaped.ContainsKey('serviceBusTopicsReason')) { $inventoryShaped['serviceBusTopicsReason'] } else { $notReadReason }
    $r['apimGlobalPolicy'] = @(if ($inventoryShaped.ContainsKey('apimGlobalPolicy')) { $inventoryShaped['apimGlobalPolicy'] })
    $r['apimGlobalPolicyMeasured'] = [bool]($inventoryShaped.ContainsKey('apimGlobalPolicyMeasured') -and $inventoryShaped['apimGlobalPolicyMeasured'])
    $r['apimGlobalPolicyComplete'] = [bool]($inventoryShaped.ContainsKey('apimGlobalPolicyComplete') -and $inventoryShaped['apimGlobalPolicyComplete'])
    $r['apimGlobalPolicyReason'] = if ($inventoryShaped.ContainsKey('apimGlobalPolicyReason')) { $inventoryShaped['apimGlobalPolicyReason'] } else { $notReadReason }
    $r['apimApis'] = @(if ($inventoryShaped.ContainsKey('apimApis')) { $inventoryShaped['apimApis'] })
    $r['apimApisMeasured'] = [bool]($inventoryShaped.ContainsKey('apimApisMeasured') -and $inventoryShaped['apimApisMeasured'])
    $r['apimApisComplete'] = [bool]($inventoryShaped.ContainsKey('apimApisComplete') -and $inventoryShaped['apimApisComplete'])
    $r['apimApisReason'] = if ($inventoryShaped.ContainsKey('apimApisReason')) { $inventoryShaped['apimApisReason'] } else { $notReadReason }
    $r['apimNamedValues'] = @(if ($inventoryShaped.ContainsKey('apimNamedValues')) { $inventoryShaped['apimNamedValues'] })
    $r['apimNamedValuesMeasured'] = [bool]($inventoryShaped.ContainsKey('apimNamedValuesMeasured') -and $inventoryShaped['apimNamedValuesMeasured'])
    $r['apimNamedValuesComplete'] = [bool]($inventoryShaped.ContainsKey('apimNamedValuesComplete') -and $inventoryShaped['apimNamedValuesComplete'])
    $r['apimNamedValuesReason'] = if ($inventoryShaped.ContainsKey('apimNamedValuesReason')) { $inventoryShaped['apimNamedValuesReason'] } else { $notReadReason }
    $r['webAppAuth'] = @(if ($inventoryShaped.ContainsKey('webAppAuth')) { $inventoryShaped['webAppAuth'] })
    $r['webAppAuthMeasured'] = [bool]($inventoryShaped.ContainsKey('webAppAuthMeasured') -and $inventoryShaped['webAppAuthMeasured'])
    $r['webAppAuthComplete'] = [bool]($inventoryShaped.ContainsKey('webAppAuthComplete') -and $inventoryShaped['webAppAuthComplete'])
    $r['webAppAuthReason'] = if ($inventoryShaped.ContainsKey('webAppAuthReason')) { $inventoryShaped['webAppAuthReason'] } else { $notReadReason }

    # ---- firewall policy rule-collection group parsing (AB#400) ----
    # properties.ruleCollections is a nested dynamic array (rule collections -> rules)
    # that Resource Graph hands back as-is; walking it needs real conditional logic,
    # not just KQL projection, so the walk happens here in PowerShell. A single
    # malformed/unexpected-shape rule-collection group must not blank out every OTHER
    # (perfectly fine) group from the same run, so each row gets its own try/catch —
    # a parse error is logged per-group, not per-run, and collection continues with a
    # placeholder entry that records what happened via `parseError`.
    $firewallPolicyRuleGroups = @()
    foreach ($group in $r['firewallPolicyRuleGroups']) {
        if (-not $group) { continue }
        try {
            $ruleCollections = @($group.ruleCollections)
            $ruleCount = 0
            foreach ($rc in $ruleCollections) { $ruleCount += @($rc.rules).Count }
            $firewallPolicyRuleGroups += [pscustomobject]@{
                name                = $group.name
                resourceGroup       = $group.resourceGroup
                policyName          = $group.policyName
                priority            = $group.priority
                ruleCollectionCount = $ruleCollections.Count
                ruleCount           = $ruleCount
                parseError          = $null
            }
        }
        catch {
            Write-Warning "Invoke-Collect: firewall policy rule-collection group '$($group.name)' (policy '$($group.policyName)') failed to parse — skipping this group and continuing (AB#400): $($_.Exception.Message)"
            $firewallPolicyRuleGroups += [pscustomobject]@{
                name                = $group.name
                resourceGroup       = $group.resourceGroup
                policyName          = $group.policyName
                priority            = $group.priority
                ruleCollectionCount = 0
                ruleCount           = 0
                parseError          = $_.Exception.Message
            }
        }
    }

    # ---- empty-data guard (AB#401) ----
    # A collect that returns literally nothing across every requested query is a
    # strong signal something is mis-configured (missing Reader RBAC, the wrong
    # tenant/subscription selected in the current Az context, an empty or
    # inaccessible -ManagementGroupId, or a -Categories filter that matched nothing)
    # rather than a genuinely empty estate — surface a diagnostic hint instead of
    # silently handing an empty dataset to the assess/report layers.
    $totalRows = 0
    # Only datasets count: a scalar flag such as diagnosticCoverageMeasured, and the sentence beside it (`...Reason`), is not a returned row.
    foreach ($k in $r.Keys) { if ($null -eq $r[$k] -or $r[$k] -is [bool] -or $r[$k] -is [string]) { continue }; $totalRows += @($r[$k]).Count }
    if ($totalRows -eq 0) {
        $scopeHint = if ($ManagementGroupId) { "management group '$ManagementGroupId'" } else { 'the current subscription/tenant context' }
        Write-Warning ("Invoke-Collect: no resources were returned for any collected query, scoped to {0}. This usually means (1) the signed-in identity is missing the Reader role at that scope, (2) the wrong tenant/subscription is selected in the current Az context, (3) -ManagementGroupId points at an empty or inaccessible management group, or (4) -Categories filtered out every query that would otherwise have run — verify RBAC and scope before treating this as a genuinely empty estate." -f $scopeHint)
    }

    # ---- unique tag-key/value aggregation across subscriptions (AB#367) ----
    # $r.subscriptions[*].tags is a per-subscription dynamic bag (the KQL `tags`
    # column deserializes to a PSCustomObject keyed by tag name, or $null when a
    # subscription has no tags). The old code just concatenated those raw bags
    # (`ForEach-Object { $_.tags }`), which duplicated a value every time two
    # subscriptions shared it and never actually rolled values up per key.
    # Aggregate into one entry per distinct tag KEY with the deduplicated, sorted
    # set of values seen for that key across every subscription instead.
    $tagValuesByKey = [ordered]@{}
    foreach ($sub in $r.subscriptions) {
        $bag = $sub.tags
        if ($null -eq $bag) { continue }
        foreach ($prop in $bag.PSObject.Properties) {
            $key = $prop.Name
            $value = $prop.Value
            if ($null -eq $value) { continue }
            if (-not $tagValuesByKey.Contains($key)) {
                $tagValuesByKey[$key] = [System.Collections.Generic.HashSet[string]]::new()
            }
            [void] $tagValuesByKey[$key].Add([string] $value)
        }
    }
    $tags = @(
        foreach ($key in ($tagValuesByKey.Keys | Sort-Object)) {
            [pscustomobject]@{
                key    = $key
                values = @($tagValuesByKey[$key] | Sort-Object)
            }
        }
    )

    # ---- policy compliance state and initiative definitions (AB#6792/#6793/#6794) ------------
    # `policyInitiatives` costs NO extra Azure call: Get-ScoutRawInventory's tenant-wide pass
    # (above, TenantWideDefinitionsOnly) already collects policy set definitions unconditionally
    # for every assessment collect, as `AZSC/Management/PolicySetDefinition` envelope rows in
    # $rawInventory.Resources -- nothing downstream of this function read them before this
    # feature. Extracting them here adds zero round-trips.
    $policyInitiatives = @()
    if ($rawInventory -and $rawInventory.PSObject.Properties['Resources'] -and $rawInventory.Resources) {
        $initiativeEnvelope = @($rawInventory.Resources | Where-Object { $_ -and $_.PSObject.Properties['type'] -and $_.type -eq 'AZSC/Management/PolicySetDefinition' })
        $policyInitiatives = @(
            foreach ($envelope in $initiativeEnvelope) {
                if (-not $envelope.PSObject.Properties['properties'] -or -not $envelope.properties) { continue }
                foreach ($item in @($envelope.properties)) {
                    if (-not $item) { continue }
                    # Raw ARM REST list-response shape (camelCase); PowerShell property lookup is
                    # case-insensitive, so `.Id`/`.DisplayName` below match the JSON `id`/
                    # `displayName` keys without a separate case-normalising pass.
                    $itemId = if ($item.PSObject.Properties['Id']) { [string]$item.Id } else { $null }
                    if ([string]::IsNullOrWhiteSpace($itemId)) { continue }
                    $props = if ($item.PSObject.Properties['Properties']) { $item.Properties } else { $null }
                    $displayName = if ($props -and $props.PSObject.Properties['DisplayName']) { [string]$props.DisplayName } else { $null }
                    $policyType  = if ($props -and $props.PSObject.Properties['PolicyType']) { [string]$props.PolicyType } else { $null }
                    $version = $null
                    if ($props -and $props.PSObject.Properties['Metadata'] -and $props.Metadata -and $props.Metadata.PSObject.Properties['Version']) {
                        $version = [string]$props.Metadata.Version
                    }
                    $policyCount = $null
                    if ($props -and $props.PSObject.Properties['PolicyDefinitions'] -and $props.PolicyDefinitions) {
                        $policyCount = @($props.PolicyDefinitions).Count
                    }
                    [pscustomobject]@{
                        Id          = $itemId
                        DisplayName = $displayName
                        PolicyType  = $policyType
                        Version     = $version
                        PolicyCount = $policyCount
                    }
                }
            }
        )
        # A policy set definition can be visible from more than one subscription context in a
        # multi-subscription tenant (the built-in ones are tenant-global); collapse to one row
        # per distinct id so Resolve-ScoutAssignedInitiative sees each initiative once.
        $policyInitiatives = @($policyInitiatives | Sort-Object Id -Unique)
    }

    # ---- governance.policyDefinitions / governance.policySetDefinitions (AB#7066) -------------
    # Same source as `policyInitiatives` immediately above: Get-ScoutTenantWideResource already
    # appends AZSC/Management/PolicyDefinition and AZSC/Management/PolicySetDefinition envelopes
    # to $rawInventory.Resources on every assessment collect (the TenantWideDefinitionsOnly
    # sweep is unconditional -- see the $rawArgs comment above), so extracting them here adds
    # zero Azure round-trips, exactly like policyInitiatives.
    #
    # Unlike policyInitiatives (which flattens to five PascalCase scalar fields for
    # Resolve-ScoutAssignedInitiative), these rows are kept as the RAW ARM REST list-response
    # shape (id/name/type/properties) with `properties` whole -- the same convention
    # governance.policyAssignments above uses (Get-ScoutGovernanceDataset never flattens its
    # `properties` object either), so a rule's JSONPath (@.properties.policyType,
    # @.properties.metadata.category, @.properties.parameters, @.properties.policyRule.then.effect)
    # resolves against these exactly as it does against a policy assignment.
    function Get-ScoutTenantWideDefinitionRow {
        param([Parameter(Mandatory)] [string] $EnvelopeType)
        @(
            if ($rawInventory -and $rawInventory.PSObject.Properties['Resources'] -and $rawInventory.Resources) {
                $envelopes = @($rawInventory.Resources | Where-Object { $_ -and $_.PSObject.Properties['type'] -and $_.type -eq $EnvelopeType })
                foreach ($envelope in $envelopes) {
                    if (-not $envelope.PSObject.Properties['properties'] -or -not $envelope.properties) { continue }
                    foreach ($item in @($envelope.properties)) {
                        # `id` is read case-insensitively (PowerShell property lookup), matching
                        # the raw ARM REST list-response shape's `id` field -- see the
                        # policyInitiatives block above for the same idiom.
                        if ($item -and $item.PSObject.Properties['Id'] -and -not [string]::IsNullOrWhiteSpace([string]$item.Id)) { $item }
                    }
                }
            }
        )
    }
    # A definition can be visible from more than one subscription's ARM REST sweep in a
    # multi-subscription tenant (built-ins repeat per subscription); collapse to one row per
    # distinct id, matching the policyInitiatives dedup immediately above.
    $policyDefinitions = @(Get-ScoutTenantWideDefinitionRow -EnvelopeType 'AZSC/Management/PolicyDefinition' | Sort-Object Id -Unique)
    $policySetDefinitions = @(Get-ScoutTenantWideDefinitionRow -EnvelopeType 'AZSC/Management/PolicySetDefinition' | Sort-Object Id -Unique)

    # ---- invocation-local security/policy sweep reuse (AB#7279) -------------------------------
    # The completed inventory extraction already appends one AZSC/Subscription/
    # SecurityPolicySweep envelope per subscription. A combined inventory + assessment run hands
    # those same rows back through -FromInventory. Re-querying Defender pricing, alerts,
    # assessments, secure scores and policy states here repeated every remote call in that sweep.
    #
    # Dataset PRESENCE is deliberately separate from row count. `Success + @()` is a successful
    # empty result, while `Unavailable/Skipped + @()` is an explicit collection outcome; neither
    # is permission to retry. Only a dataset with neither a value property nor a CollectionStatus
    # entry is genuinely missing and eligible for live fallback. This distinction also keeps
    # -OfflineFromInventory network-free without turning an explicit failure into fabricated data.
    function Get-ScoutSweepPropertyValue {
        param($Object, [Parameter(Mandatory)] [string] $Name)
        if ($null -eq $Object) { return $null }
        if ($Object -is [System.Collections.IDictionary]) {
            foreach ($key in $Object.Keys) {
                if ([string]$key -ieq $Name) { return $Object[$key] }
            }
            return $null
        }
        $property = $Object.PSObject.Properties[$Name]
        if ($property) { return $property.Value }
        return $null
    }

    function Test-ScoutSweepPropertyExists {
        param($Object, [Parameter(Mandatory)] [string] $Name)
        if ($null -eq $Object) { return $false }
        if ($Object -is [System.Collections.IDictionary]) {
            return [bool](@($Object.Keys | Where-Object { [string]$_ -ieq $Name }).Count -gt 0)
        }
        return [bool]$Object.PSObject.Properties[$Name]
    }

    function Get-ScoutSweepSubscriptionId {
        param($Sweep)
        return [string](Get-ScoutSweepPropertyValue -Object $Sweep -Name 'subscriptionId')
    }

    function Test-ScoutSweepDatasetSupplied {
        param($Sweep, [Parameter(Mandatory)] [string] $Dataset)
        $properties = Get-ScoutSweepPropertyValue -Object $Sweep -Name 'properties'
        if ($null -eq $properties) { return $false }
        if (Test-ScoutSweepPropertyExists -Object $properties -Name $Dataset) { return $true }
        $status = Get-ScoutSweepPropertyValue -Object $properties -Name 'CollectionStatus'
        return (Test-ScoutSweepPropertyExists -Object $status -Name $Dataset)
    }

    function Get-ScoutSweepDatasetRows {
        param($Sweep, [Parameter(Mandatory)] [string] $Dataset)
        $properties = Get-ScoutSweepPropertyValue -Object $Sweep -Name 'properties'
        if (-not (Test-ScoutSweepPropertyExists -Object $properties -Name $Dataset)) { return @() }
        $value = Get-ScoutSweepPropertyValue -Object $properties -Name $Dataset
        if ($null -eq $value) { return @() }
        return @($value)
    }

    function New-ScoutSweepMap {
        param([object[]] $Sweeps)
        $map = @{}
        foreach ($sweep in @($Sweeps | Where-Object { $_ } | Sort-Object `
                    @{ Expression = { Get-ScoutSweepSubscriptionId $_ } }, `
                    @{ Expression = { [string](Get-ScoutSweepPropertyValue -Object $_ -Name 'id') } })) {
            $subscriptionId = Get-ScoutSweepSubscriptionId $sweep
            if ([string]::IsNullOrWhiteSpace($subscriptionId) -or $map.ContainsKey($subscriptionId)) { continue }
            $map[$subscriptionId] = $sweep
        }
        return $map
    }

    if (-not (Get-Command Get-ScoutGovernanceReadSummary -ErrorAction SilentlyContinue)) {
        . (Join-Path $PSScriptRoot 'Get-ScoutGovernanceReadSummary.ps1')
    }
    $inventorySweepResults = @(
        if ($rawInventory -and $rawInventory.PSObject.Properties['Resources'] -and $rawInventory.Resources) {
            $rawInventory.Resources | Where-Object {
                $_ -and $_.PSObject.Properties['type'] -and
                [string]$_.type -ieq 'AZSC/Subscription/SecurityPolicySweep'
            }
        }
    )
    $inventorySweepMap = New-ScoutSweepMap -Sweeps $inventorySweepResults

    # Normalise subscriptions into one deterministically ordered entry per id. These are the only
    # subscriptions eligible for fallback; an explicit sweep row remains reusable even if the raw
    # subscription container query failed and therefore omitted its matching subscription object.
    $sweepSubscriptionMap = @{}
    foreach ($subscription in @($r.subscriptions | Where-Object { $_ -and $_.PSObject.Properties['id'] } | Sort-Object id)) {
        $subscriptionId = [string]$subscription.id
        if ([string]::IsNullOrWhiteSpace($subscriptionId) -or $sweepSubscriptionMap.ContainsKey($subscriptionId)) { continue }
        $sweepSubscriptionMap[$subscriptionId] = $subscription
    }
    $sweepSubscriptions = @($sweepSubscriptionMap.Keys | Sort-Object | ForEach-Object { $sweepSubscriptionMap[$_] })

    function Get-ScoutMissingSweepSubscriptions {
        param([string[]] $Datasets)
        @(
            foreach ($subscription in $sweepSubscriptions) {
                $subscriptionId = [string]$subscription.id
                $localSweep = if ($inventorySweepMap.ContainsKey($subscriptionId)) { $inventorySweepMap[$subscriptionId] } else { $null }
                $missing = $null -eq $localSweep
                if (-not $missing) {
                    foreach ($dataset in $Datasets) {
                        if (-not (Test-ScoutSweepDatasetSupplied -Sweep $localSweep -Dataset $dataset)) {
                            $missing = $true
                            break
                        }
                    }
                }
                if ($missing) { $subscription }
            }
        )
    }

    function Get-ScoutMergedSweepDatasetRows {
        param(
            [Parameter(Mandatory)] [string] $Dataset,
            [object[]] $RemoteSweeps = @()
        )
        $remoteMap = New-ScoutSweepMap -Sweeps $RemoteSweeps
        $subscriptionIds = @($inventorySweepMap.Keys + $remoteMap.Keys | Sort-Object -Unique)
        $rows = @(
            foreach ($subscriptionId in $subscriptionIds) {
                $localSweep = if ($inventorySweepMap.ContainsKey($subscriptionId)) { $inventorySweepMap[$subscriptionId] } else { $null }
                $sweep = if ($localSweep -and (Test-ScoutSweepDatasetSupplied -Sweep $localSweep -Dataset $Dataset)) {
                    $localSweep
                }
                elseif ($remoteMap.ContainsKey($subscriptionId)) {
                    $remoteMap[$subscriptionId]
                }
                else { $null }
                if (-not $sweep) { continue }
                $subscriptionName = [string](Get-ScoutSweepPropertyValue -Object $sweep -Name 'subscriptionName')
                foreach ($row in @(Get-ScoutSweepDatasetRows -Sweep $sweep -Dataset $Dataset)) {
                    if (-not $row) { continue }
                    $row | Add-Member -NotePropertyName SubscriptionId -NotePropertyValue $subscriptionId -Force
                    $row | Add-Member -NotePropertyName SubscriptionName -NotePropertyValue $subscriptionName -Force -PassThru
                }
            }
        )
        return @($rows | Sort-Object SubscriptionId, Id, Name, DisplayName)
    }

    $policyComplianceStates = @()
    $defenderAlerts = @()
    $defenderAssessments = @()
    $defenderSecureScores = @()
    $defenderRegulatoryStandards = @()
    $policyRemoteSubscriptions = @()
    $remoteSweepResults = @()
    if ($IncludePolicyCompliance) {
        $policyDatasets = @('PolicyComplianceStates', 'DefenderAlerts', 'DefenderAssessments', 'DefenderSecureScores', 'DefenderRegulatoryStandards')
        $policyRemoteSubscriptions = @(Get-ScoutMissingSweepSubscriptions -Datasets $policyDatasets)
        if ($policyRemoteSubscriptions.Count -gt 0 -and -not $OfflineFromInventory) {
            try {
                if (-not (Get-Command Get-ScoutSubscriptionSecurityPolicySweep -ErrorAction SilentlyContinue)) {
                    . (Join-Path $PSScriptRoot 'Get-ScoutSubscriptionSecurityPolicySweep.ps1')
                }
                $remoteSweepResults = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $policyRemoteSubscriptions)
            }
            catch {
                Write-Warning "Invoke-Collect: the policy compliance sweep failed; the compliance assessment will report Not assessed rather than a fabricated score: $($_.Exception.Message)"
                $remoteSweepResults = @()
            }
        }
        $policyComplianceStates = @(Get-ScoutMergedSweepDatasetRows -Dataset 'PolicyComplianceStates' -RemoteSweeps $remoteSweepResults)
        $defenderAlerts = @(Get-ScoutMergedSweepDatasetRows -Dataset 'DefenderAlerts' -RemoteSweeps $remoteSweepResults)
        $defenderAssessments = @(Get-ScoutMergedSweepDatasetRows -Dataset 'DefenderAssessments' -RemoteSweeps $remoteSweepResults)
        $defenderSecureScores = @(Get-ScoutMergedSweepDatasetRows -Dataset 'DefenderSecureScores' -RemoteSweeps $remoteSweepResults)
        $defenderRegulatoryStandards = @(Get-ScoutMergedSweepDatasetRows -Dataset 'DefenderRegulatoryStandards' -RemoteSweeps $remoteSweepResults)
    }

    # DefenderPricing in the inventory sweep is the Az.Security representation of the same
    # Microsoft.Security/pricings endpoint Get-ScoutDefenderPlanSweep calls through ARM. Project
    # it to the established security.defenderPlans contract locally; only subscriptions with no
    # explicit DefenderPricing dataset fall back to ARM.
    function ConvertTo-ScoutDefenderPlanFromSweep {
        param($Pricing, $Sweep)
        $subscriptionId = Get-ScoutSweepSubscriptionId $Sweep
        $subscriptionName = [string](Get-ScoutSweepPropertyValue -Object $Sweep -Name 'subscriptionName')
        $nestedProperties = Get-ScoutSweepPropertyValue -Object $Pricing -Name 'properties'
        $name = [string](Get-ScoutSweepPropertyValue -Object $Pricing -Name 'name')
        $pricingTier = Get-ScoutSweepPropertyValue -Object $Pricing -Name 'pricingTier'
        if ($null -eq $pricingTier) { $pricingTier = Get-ScoutSweepPropertyValue -Object $nestedProperties -Name 'pricingTier' }
        $subPlan = Get-ScoutSweepPropertyValue -Object $Pricing -Name 'subPlan'
        if ($null -eq $subPlan) { $subPlan = Get-ScoutSweepPropertyValue -Object $nestedProperties -Name 'subPlan' }
        [pscustomobject]@{
            id               = [string](Get-ScoutSweepPropertyValue -Object $Pricing -Name 'id')
            name             = $name
            subscriptionId   = $subscriptionId
            subscriptionName = $subscriptionName
            properties       = [pscustomobject]@{
                pricingTier = if ($null -eq $pricingTier) { $null } else { [string]$pricingTier }
                subPlan     = if ($null -eq $subPlan) { $null } else { [string]$subPlan }
            }
        }
    }

    # A missing policy/detail sweep above also returned DefenderPricing. Fold those fallback rows
    # into this invocation's reuse map so IncludePolicyCompliance does not immediately query the
    # same subscription's pricing endpoint again through Get-ScoutDefenderPlanSweep.
    $remoteSweepMap = New-ScoutSweepMap -Sweeps $remoteSweepResults
    $defenderSweepMap = @{}
    foreach ($subscriptionId in @($inventorySweepMap.Keys + $remoteSweepMap.Keys | Sort-Object -Unique)) {
        $localSweep = if ($inventorySweepMap.ContainsKey($subscriptionId)) { $inventorySweepMap[$subscriptionId] } else { $null }
        if ($localSweep -and (Test-ScoutSweepDatasetSupplied -Sweep $localSweep -Dataset 'DefenderPricing')) {
            $defenderSweepMap[$subscriptionId] = $localSweep
        }
        elseif ($remoteSweepMap.ContainsKey($subscriptionId) -and
            (Test-ScoutSweepDatasetSupplied -Sweep $remoteSweepMap[$subscriptionId] -Dataset 'DefenderPricing')) {
            $defenderSweepMap[$subscriptionId] = $remoteSweepMap[$subscriptionId]
        }
    }

    $defenderPlans = @(
        foreach ($sweep in @($defenderSweepMap.Values)) {
            if (-not (Test-ScoutSweepDatasetSupplied -Sweep $sweep -Dataset 'DefenderPricing')) { continue }
            foreach ($pricing in @(Get-ScoutSweepDatasetRows -Sweep $sweep -Dataset 'DefenderPricing')) {
                if ($pricing) { ConvertTo-ScoutDefenderPlanFromSweep -Pricing $pricing -Sweep $sweep }
            }
        }
    )
    $defenderRemoteSubscriptions = @(
        foreach ($subscription in $sweepSubscriptions) {
            if (-not $defenderSweepMap.ContainsKey([string]$subscription.id)) { $subscription }
        }
    )
    # Issue #104: every subscription must have ANSWERED for security.defenderPlans to count as complete. A subscription
    # the inventory pass read but whose Defender pricing read was Unavailable, one the fallback sweep threw on, and one
    # nobody read (an offline render) are all missing from the list -- the same shape as "this subscription has no plan".
    $defenderFailed = 0
    $defenderNotAsked = 0
    $defenderOutcome = @{ Asked = 0; Failed = 0 }
    if ($defenderRemoteSubscriptions.Count -gt 0 -and -not $OfflineFromInventory) {
        try {
            if (-not (Get-Command Get-ScoutDefenderPlanSweep -ErrorAction SilentlyContinue)) {
                . (Join-Path $PSScriptRoot 'Get-ScoutDefenderPlanSweep.ps1')
            }
            $defenderSweepArguments = @{ Subscriptions = $defenderRemoteSubscriptions }
            # Stand-ins written before this contract do not declare -Outcome; the call is then trusted when it did not throw.
            if ((Get-Command Get-ScoutDefenderPlanSweep).Parameters.ContainsKey('Outcome')) { $defenderSweepArguments.Outcome = $defenderOutcome }
            $defenderPlans += @(Get-ScoutDefenderPlanSweep @defenderSweepArguments)
            $defenderFailed += [int]$defenderOutcome['Failed']
        }
        catch {
            $defenderFailed += $defenderRemoteSubscriptions.Count
            Write-Warning "Invoke-Collect: the Defender plan sweep failed; security.defenderPlans will omit the affected subscriptions for this run: $($_.Exception.Message)"
        }
    }
    # An offline render never asks: those subscriptions are UNREAD (the flag stays false and the reason says so), but nothing
    # failed, so they are not a collection-health row.
    elseif ($defenderRemoteSubscriptions.Count -gt 0) { $defenderNotAsked = $defenderRemoteSubscriptions.Count }
    foreach ($defenderSweep in @($defenderSweepMap.Values)) {
        $defenderPricingStatus = Get-ScoutSweepPropertyValue -Object (Get-ScoutSweepPropertyValue -Object (Get-ScoutSweepPropertyValue -Object $defenderSweep -Name 'properties') -Name 'CollectionStatus') -Name 'DefenderPricing'
        if ($null -ne $defenderPricingStatus -and [string]$defenderPricingStatus -in @('Unavailable', 'Failed')) { $defenderFailed++ }
    }
    $defenderAsked = @($sweepSubscriptions).Count
    $defenderSummary = Get-ScoutGovernanceReadSummary -Label 'Defender plans' -Unit 'subscription(s)' -Asked $defenderAsked -Failed ($defenderFailed + $defenderNotAsked) `
        -NothingAskedReason 'Defender plans were not read: no subscription was available to read from.'
    $r['defenderPlansComplete'] = [bool]$defenderSummary.Available
    $r['defenderPlansReason'] = $defenderSummary.Reason
    $defenderPlans = @($defenderPlans | Where-Object { $_ } | Sort-Object subscriptionId, id, name)

    Write-Verbose ('Invoke-Collect: security/policy sweep reuse -- inventory sweeps={0}; policy fallback subscriptions={1}; Defender-plan fallback subscriptions={2}; offline={3}.' -f
        $inventorySweepMap.Count, @($policyRemoteSubscriptions).Count, @($defenderRemoteSubscriptions).Count, [bool]$OfflineFromInventory)

    # ---- Microsoft Entra External ID default cross-tenant access policy (AB#7098) ----
    # domains.identity.externalIdentitiesPolicy shipped as a top-level Identity domain gap
    # (docs/reference/service-coverage-gap.md: "Microsoft Entra External ID -- Not collected").
    # Graph-backed, not ARM/ARG-indexed -- see this file's header for why every other `entra/*`
    # Identity manifest is deliberately excluded from the KQL pack above. One Graph call, gated on
    # -Scope not being 'ArmOnly' (the one place in this function that switch is honoured today):
    # an ArmOnly run has no reason to attempt Graph auth, and a tenant without Graph consent must
    # not fail the whole collect over one optional field. `Collected = $false` (never a thrown
    # exception or a missing key) is what a rule -- or a report renderer -- reading this field sees
    # on any failure, same contract as `devops.available`/`finops.available`.
    $externalIdentitiesPolicy = [pscustomobject]@{ Collected = $false }
    if ($Scope -ne 'ArmOnly' -and -not $OfflineFromInventory) {
        try {
            if (-not (Get-Command Get-ScoutExternalIdentitiesPolicy -ErrorAction SilentlyContinue)) {
                . (Join-Path $PSScriptRoot 'Get-ScoutExternalIdentitiesPolicy.ps1')
            }
            # Collect once: reuse the inventory pass's copy of the policy when it has one.
            $inventoryPolicy = $null
            if ($rawInventory -and $rawInventory.PSObject.Properties['EntraResources']) {
                $inventoryRow = @($rawInventory.EntraResources | Where-Object {
                        $null -ne $_ -and ([string]$(if ($_.PSObject.Properties['TYPE']) { $_.TYPE } elseif ($_.PSObject.Properties['type']) { $_.type })) -ieq 'entra/externalidentities'
                    }) | Select-Object -First 1
                if ($inventoryRow) {
                    $inventoryPolicy = if ($inventoryRow.PSObject.Properties['properties']) { $inventoryRow.properties } elseif ($inventoryRow.PSObject.Properties['PROPERTIES']) { $inventoryRow.PROPERTIES } else { $null }
                }
            }
            $policyArgs = @{ TenantID = $TenantID }
            if ($null -ne $inventoryPolicy) { $policyArgs.FromInventoryPolicy = $inventoryPolicy }
            $externalIdentitiesPolicy = Get-ScoutExternalIdentitiesPolicy @policyArgs
        }
        catch {
            Write-Warning "Invoke-Collect: the External Identities policy collection failed; domains.identity.externalIdentitiesPolicy will report Collected = `$false for this run: $($_.Exception.Message)"
            $externalIdentitiesPolicy = [pscustomobject]@{ Collected = $false }
        }
    }

    # ---- Entra Conditional Access and directory roles: identity that governs access to Azure ----
    # domains.identity.conditionalAccess and domains.identity.directoryRoles. Conditional Access
    # decides who may sign in to Azure and under what proof (MFA, a compliant device, a trusted
    # location); Scout read it into `entraResources` during the inventory pass and no assessment
    # rule could see it, so every identity item that depends on it stayed Manual.
    #
    # Same source order as the External Identities block above: the inventory pass's own rows when
    # it ran Entra (no second Graph call), otherwise direct Graph GETs, and none at all for
    # -Scope ArmOnly or an offline render. Neither function throws; a failure is `Collected = $false`
    # with a `Reason`, and a rule that gates on `Collected` reads NotAssessed.
    $inventoryEntraRows = @(if ($rawInventory -and $rawInventory.PSObject.Properties['EntraResources']) { $rawInventory.EntraResources })
    $inventoryEntraOutcomes = @(if ($rawInventory -and $rawInventory.PSObject.Properties['EntraQueryOutcomes']) { $rawInventory.EntraQueryOutcomes })
    $caSkipGraph = ($Scope -eq 'ArmOnly') -or [bool]$OfflineFromInventory
    $caSkipReason = if ($Scope -eq 'ArmOnly') { 'The collect ran with -Scope ArmOnly, which makes no Microsoft Graph call.' }
        else { 'An offline render makes no Microsoft Graph call, and the inventory pass did not read Conditional Access.' }
    $conditionalAccess = $null
    try {
        if (-not (Get-Command Get-ScoutConditionalAccessPosture -ErrorAction SilentlyContinue)) {
            . (Join-Path $PSScriptRoot 'Get-ScoutConditionalAccessPosture.ps1')
        }
        $caArgs = @{ TenantID = $TenantID; EntraResources = $inventoryEntraRows; EntraQueryOutcomes = $inventoryEntraOutcomes; SkipReason = $caSkipReason }
        if ($caSkipGraph) { $caArgs.SkipGraph = $true }
        $conditionalAccess = Get-ScoutConditionalAccessPosture @caArgs
    }
    catch {
        Write-Warning "Invoke-Collect: the Conditional Access collection failed; domains.identity.conditionalAccess will report Collected = `$false for this run: $($_.Exception.Message)"
    }
    if ($null -eq $conditionalAccess) {
        $conditionalAccess = [pscustomobject][ordered]@{
            Collected = $false; Reason = 'The Conditional Access collection did not return a result.'
            securityDefaultsEnabled = $null; baselineAssessable = $false; namedLocationsCollected = $false
            policies = @(); namedLocations = @(); securityDefaultsCoverage = @()
        }
    }
    $directoryRoles = $null
    try {
        if (-not (Get-Command Get-ScoutDirectoryRolePosture -ErrorAction SilentlyContinue)) {
            . (Join-Path $PSScriptRoot 'Get-ScoutDirectoryRolePosture.ps1')
        }
        $directoryRoles = Get-ScoutDirectoryRolePosture -EntraResources $inventoryEntraRows -EntraQueryOutcomes $inventoryEntraOutcomes
    }
    catch {
        Write-Warning "Invoke-Collect: the directory role collection failed; domains.identity.directoryRoles will report Collected = `$false for this run: $($_.Exception.Message)"
    }
    if ($null -eq $directoryRoles) {
        $directoryRoles = [pscustomobject][ordered]@{
            Collected = $false; Reason = 'The directory role collection did not return a result.'
            assignments = @(); eligibilityCollected = $false
            eligibilityReason = 'The directory role collection did not return a result.'; eligibility = @()
        }
    }

    # ---- every declared dataset exists, even when nothing populated it ----
    #
    # `$r` is a hashtable, and under Set-StrictMode -Version Latest reading a key that was never
    # assigned THROWS -- it does not return $null. Two collection paths populate it: the typed
    # query pack sets a key per query it runs, and the inverted single-pass path sets only the
    # keys ConvertFrom-ScoutInventory shapes. Any dataset present in one path and not the other
    # therefore blows up the canonical-contract literal below, and because that literal is a
    # single expression the exception names whichever key it happened to hit first -- which is
    # why this presented as `privateClouds` when `avdHostPools` was equally unset.
    #
    # Seeding every declared query key with an empty array makes "collected nothing" and
    # "this path does not populate this dataset" both render as an empty collection rather than
    # a crash. It also means a new dataset added to `$q` alone can never take the shape block
    # down again, which is the failure this replaces.
    foreach ($declaredKey in $q.Keys) {
        if (-not $r.ContainsKey($declaredKey)) { $r[$declaredKey] = @() }
    }
    # Issue #106 -- a dataset is ALWAYS an array. `$x = if (...) { @(one row) } else { @() }` unrolls a
    # one-element array to a bare object (and an empty one to $null), which serialises as `{...}`
    # instead of `[{...}]`; a rule's `[*]` or filter over it then matches nothing and a
    # countEquals-0 rule reports a clean Pass. Seen live: a tenant with exactly one Front Door origin
    # group passed the origin-redundancy check. Every typed dataset and every swept dataset (the
    # keys with a `<name>Measured` companion) is normalised here, whatever produced it.
    foreach ($datasetKey in @($r.Keys)) {
        if (-not ($q.ContainsKey($datasetKey) -or $r.ContainsKey($datasetKey + 'Measured'))) { continue }
        $datasetValue = $r[$datasetKey]
        if ($datasetValue -is [bool] -or $datasetValue -is [string]) { continue }
        if ($null -eq $datasetValue) { $r[$datasetKey] = @() }
        elseif ($datasetValue -isnot [array]) { $r[$datasetKey] = @($datasetValue) }
    }

    # AB#7366 -- preserve a generic, control-plane-complete row for every object discovered by
    # the single raw pass. Specialized scalar datasets remain the assessment contract; this
    # parallel index is the honesty contract that prevents a new/unsupported type from vanishing.
    $discovery = [pscustomobject]@{
        Schema      = 'azure-scout/discovery-completeness/v1'
        GeneratedAt = (Get-Date).ToString('o')
        Summary     = [pscustomobject]@{
            Resources = 0; Detailed = 0; GenericOnly = 0; Partial = 0; Unavailable = 0
            Public = 0; Private = 0; Mixed = 0; ExposureNone = 0; ExposureUnknown = 0
            Relationships = 0
        }
        Resources = @()
        Relationships = @()
        CollectionHealth = @($rawCollectionHealth)
        Status = if ($rawInventory) { 'Unavailable' } else { 'NotCollected' }
        StatusReason = if ($rawInventory) { 'The universal discovery index could not be built.' } else { 'No raw inventory pass was available (TypedQueries source).' }
    }
    if ($rawInventory -and $rawInventory.PSObject.Properties['Resources']) {
        try {
            if (-not (Get-Command Get-ScoutResourceCompleteness -ErrorAction SilentlyContinue)) {
                . (Join-Path (Split-Path $PSScriptRoot -Parent) 'pipeline/Get-ScoutResourceCompleteness.ps1')
            }
            $discovery = Get-ScoutResourceCompleteness -Resources @($rawInventory.Resources) `
                -CollectionHealth @($rawCollectionHealth) -DiscoveryContext $DiscoveryContext
            $discoveryStatus = if (($discovery.Summary.Partial + $discovery.Summary.Unavailable) -gt 0) { 'Partial' } else { 'Complete' }
            $discoveryReason = ''
            # Issue #102 -- the index is only as wide as the pass that fed it. This function's OWN
            # raw pass reads the tables its datasets need; it does not read every Resource Graph table
            # (Get-ScoutResourceGraphDiscoveryTable), the Resource Manager cross-check, support
            # tickets or the provider detail an inventory run adds, so on the same tenant the index
            # listed 521 resources where the combined run's listed 3,114 -- and called itself
            # Complete. Say what it is. (A pass handed in with -FromInventory keeps its own verdict.)
            if (-not $FromInventory) {
                $discoveryStatus = 'Partial'
                $discoveryReason = 'This assessment-only collect read the Resource Graph tables and ARM sweeps its datasets need. It did not read every Resource Graph table or run the Resource Manager cross-check that an inventory run does, so resources outside those sources are not listed. Run an inventory (or -InventoryAndAssessment) for the full discovery index.'
            }
            $discovery | Add-Member -NotePropertyName Status -NotePropertyValue $discoveryStatus -Force
            $discovery | Add-Member -NotePropertyName StatusReason -NotePropertyValue $discoveryReason -Force
        }
        catch {
            if ($discovery.PSObject.Properties['StatusReason']) {
                $discovery.StatusReason = $_.Exception.Message
            }
            else {
                $discovery | Add-Member -NotePropertyName StatusReason -NotePropertyValue $_.Exception.Message -Force
            }
            Write-Warning "Invoke-Collect: universal discovery index unavailable: $($_.Exception.Message)"
        }
    }

    # ---- shape into the canonical contract ----
    $collect = [pscustomobject]@{
        entraResources = @(if ($rawInventory -and $rawInventory.PSObject.Properties['EntraResources']) { $rawInventory.EntraResources })
        subscriptions = $r.subscriptions
        tags          = $tags
        discovery     = $discovery
        networking    = [pscustomobject]@{
            virtualNetworks          = $r.virtualNetworks
            subnets                  = $r.subnets
            azureFirewalls           = $r.azureFirewalls
            firewallPolicyRuleGroups = $firewallPolicyRuleGroups
            vpnGateways              = $r.vpnGateways
            privateEndpoints         = $r.privateEndpoints
            privateDnsZones          = $r.privateDnsZones
            nsgPublicInbound         = $r.nsgPublicInbound
            # AB#7110 -- 13 ordinary ARG-indexed Networking types.
            applicationGateways      = $r.applicationGateways
            bastionHosts             = $r.bastionHosts
            networkConnections       = $r.networkConnections
            expressRouteCircuits     = $r.expressRouteCircuits
            frontDoors               = $r.frontDoors
            loadBalancers            = $r.loadBalancers
            natGateways              = $r.natGateways
            networkInterfaces        = $r.networkInterfaces
            networkWatchers          = $r.networkWatchers
            publicDnsZones           = $r.publicDnsZones
            routeTables              = $r.routeTables
            trafficManagerProfiles   = $r.trafficManagerProfiles
            virtualWans              = $r.virtualWans
            # AB#6928 -- connectivity relationship detail (peering pairs, gateway
            # connections, LNGs, vWAN hubs).
            vnetPeerings             = $r.vnetPeerings
            vpnConnections           = $r.vpnConnections
            localNetworkGateways     = $r.localNetworkGateways
            virtualHubs              = $r.virtualHubs
            # AB#7091 -- Networking coverage-gap close-out (Story AB#7059, Feature AB#7069,
            # Epic AB#7099). Route Server and Azure Enclave are deliberately absent -- see the
            # cdnProfiles query comment above and docs/reference/service-coverage-gap.md.
            cdnProfiles              = $r.cdnProfiles
            networkManagers          = $r.networkManagers
            firewallPolicies         = $r.firewallPolicies
            networkFunctions         = $r.networkFunctions
            # AB#9300 phase 4 -- every public IP (not just the orphaned ones costCleanup keeps) and
            # every Network Watcher flow log.
            publicIPAddresses        = $r.publicIPAddresses
            flowLogs                 = $r.flowLogs
        }
        # avdHostPools/avdSessionHosts/avdScalingPlans (AB#6819) and privateClouds (AB#6820) sit
        # under `compute`, not `domains`, alongside virtualMachines -- the existing pattern for
        # Compute-category data.
        compute       = [pscustomobject]@{
            virtualMachines = $r.virtualMachines
            avdHostPools    = $r.avdHostPools
            avdSessionHosts = $r.avdSessionHosts
            avdScalingPlans = $r.avdScalingPlans
            avdWorkspaces   = $r.avdWorkspaces
            privateClouds   = $r.privateClouds
            # AB#7088 (folds in AB#7071) -- Compute coverage-gap close-out.
            computeFleets       = $r.computeFleets
            batchAccounts       = $r.batchAccounts
            dedicatedHostGroups = $r.dedicatedHostGroups
            vmImageTemplates    = $r.vmImageTemplates
            quantumWorkspaces   = $r.quantumWorkspaces
            nutanixNodes        = $r.nutanixNodes
            # AB#9300 phase 4 -- Virtual Machine Scale Sets.
            virtualMachineScaleSets = $r.virtualMachineScaleSets
        }
        management    = [pscustomobject]@{
            # AB#6895: was hardcoded @(), so no run in the product's history ever reported a
            # Recovery Services vault -- while backupProtectedItems returned rows, leaving a child
            # with no parent (the AB#6845 class). The vault itself lives in the ordinary
            # `resources` table, not in recoveryservicesresources, so the inverted path shapes it
            # from rows the raw pass already holds and it costs no extra round-trip.
            #
            # Read defensively: the typed-query path has no such key, and a dot-access would throw
            # PropertyNotFound under StrictMode.
            # `$r` is a HASHTABLE. `$r.PSObject.Properties['x']` is the dictionary adapter's member
            # list -- Keys, Values, Count -- and never the keys themselves, so that guard was
            # unconditionally false and this read returned `@()` on every run regardless of what
            # had been collected (AB#6896). `ContainsKey` is the only correct test here.
            recoveryVaults = @(if ($r.ContainsKey('recoveryVaults')) { $r['recoveryVaults'] } else { @() })
            deployments = $r.deployments
            logAnalyticsWorkspaces = $r.logAnalyticsWorkspaces
            # The right-hand side of XR-BKP-01/02 (AB#6835). Filed under management because that
            # is where the vault lives, not under compute where the protected VM does.
            backupProtectedItems = $r.backupProtectedItems
            # AB#7065: was a manifest that only ever rendered an Excel worksheet -- Azure Update
            # Manager schedule/patch-configuration data never reached the assessment payload.
            maintenanceConfigurations = $r.maintenanceConfigurations
            # AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Management plumbing.
            advisorScores = $r.advisorScores
            # Issue #104: $true only when every subscription's Advisor-score GET answered (a failed read and "no score" are both an empty list).
            advisorScoresComplete = [bool]$r['advisorScoresComplete']
            advisorScoresReason = $r['advisorScoresReason']
            automationAccounts = $r.automationAccounts
            recoveryVaultBackupPolicies = $r.recoveryVaultBackupPolicies
            lighthouseDelegations = $r.lighthouseDelegations
            # AB#7085 (Story AB#7071, Feature AB#7069, Epic AB#7099) -- Management and governance
            # coverage-gap plumbing. managedGrafana surfaces under `devops.managedGrafana`
            # (AB#7084) -- also tagged 'Management' in the category map above, not duplicated here.
            automanageConfigurationProfiles = $r.automanageConfigurationProfiles
            managedApplications = $r.managedApplications
            resourceMoverCollections = $r.resourceMoverCollections
            defenderEasmWorkspaces = $r.defenderEasmWorkspaces
        }
        # AB#7107/AB#7108 -- Update Manager's own assessment/installation history, a new
        # top-level section for the same reason `monitor` is one: the data spans both Azure VMs
        # and Arc-enabled servers, not one existing category's resource type. See the canonical
        # contract comment at the top of this file.
        updateManager = [pscustomobject]@{
            patchAssessments   = $r.patchAssessments
            patchInstallations = $r.patchInstallations
        }
        # AB#6903: was hardcoded @() -- see the sweep above.
        # AB#7063: wafPolicies/ddosProtectionPlans/applicationSecurityGroups (AB#7063, Story
        # AB#7059, Feature AB#7069, Epic AB#7099) -- ordinary ARG-indexed types, see the query
        # pack above for what was deliberately deferred (DefenderAlerts/Assessments/SecureScore/
        # Pricing) and why.
        security      = [pscustomobject]@{
            defenderPlans = $defenderPlans
            defenderPlansComplete = [bool]$r['defenderPlansComplete']
            defenderPlansReason = $r['defenderPlansReason']
            wafPolicies = $r.wafPolicies
            ddosProtectionPlans = $r.ddosProtectionPlans
            applicationSecurityGroups = $r.applicationSecurityGroups
            # AB#7059 -- read out of the same policy-compliance sweep call above; empty (not
            # missing) when -IncludePolicyCompliance was not requested for this run, same
            # "Collected = never a thrown exception" contract every other gated dataset here uses.
            defenderAlerts = $defenderAlerts
            defenderAssessments = $defenderAssessments
            defenderSecureScores = $defenderSecureScores
            defenderRegulatoryStandards = $defenderRegulatoryStandards
        }
        governance    = [pscustomobject]@{
            managementGroups = @()
            # Issue #104: set by Import-Governance, which is what reads management groups; false until it has.
            managementGroupsAvailable = $false
            managementGroupsReason = $governanceNotRead
            policyAssignments = $rawGovernance.policyAssignments
            # AB#7066: definitions BEHIND an assignment/initiative were never surfaced, only the
            # assignment itself -- see the extraction block above for the source and shape.
            policyDefinitions = $policyDefinitions
            policySetDefinitions = $policySetDefinitions
            roleAssignments = $rawGovernance.roleAssignments
            budgets = $rawGovernance.budgets
            resourceLocks = $rawGovernance.resourceLocks
            # Issue #104: $true only when EVERY read of the dataset answered; the Reason says how many did not. The rules
            # gate on the flags and read NotAssessed. Import-Governance reuses all of this when `governanceRead` is $true.
            policyAssignmentsAvailable = $rawGovernance.policyAssignmentsAvailable
            policyAssignmentsReason = $rawGovernance.policyAssignmentsReason
            roleAssignmentsAvailable = $rawGovernance.roleAssignmentsAvailable
            roleAssignmentsReason = $rawGovernance.roleAssignmentsReason
            budgetsAvailable = $rawGovernance.budgetsAvailable
            budgetsReason = $rawGovernance.budgetsReason
            resourceLocksAvailable = $rawGovernance.resourceLocksAvailable
            resourceLocksReason = $rawGovernance.resourceLocksReason
            governanceRead = $rawGovernance.governanceRead
            policyDefinitionsComplete = [bool]$r['policyDefinitionsComplete']
            policyDefinitionsReason = $r['policyDefinitionsReason']
            policySetDefinitionsComplete = [bool]$r['policySetDefinitionsComplete']
            policySetDefinitionsReason = $r['policySetDefinitionsReason']
            # Azure RBAC PIM -- read by Get-ScoutRbacScheduleDataset, no longer hard-coded empty.
            # The three flags are $true only when the read answered for EVERY subscription, and
            # the *Reason fields say why not; rules gate on the flags and read NotAssessed.
            pimEligibility = $rawGovernance.pimEligibility
            pimEligibilityAvailable = $rawGovernance.pimEligibilityAvailable
            pimEligibilityReason = $rawGovernance.pimEligibilityReason
            roleAssignmentSchedules = $rawGovernance.roleAssignmentSchedules
            roleAssignmentSchedulesMeasured = $rawGovernance.roleAssignmentSchedulesMeasured
            roleAssignmentSchedulesReason = $rawGovernance.roleAssignmentSchedulesReason
            privilegedAccessMeasured = $rawGovernance.privilegedAccessMeasured
            # True when the read ran in this collect pass; Import-Governance then reuses it.
            rbacSchedulesRead = $rawGovernance.rbacSchedulesRead
            classicAdministrators = @()
        }
        costCleanup   = [pscustomobject]@{ orphanedDisks = $r.orphanedDisks; orphanedPips = $r.orphanedPips }
        # diagnosticCoverageMeasured is false when no diagnostic-settings sweep ran (the typed-query
        # path, or a raw pass without it); the coverage rules gate on it and report NotAssessed.
        opsPosture    = [pscustomobject]@{
            diagnosticCoverage         = $r.diagnosticCoverage
            diagnosticCoverageMeasured = [bool]$r['diagnosticCoverageMeasured']
            diagnosticCoverageComplete = [bool]$r['diagnosticCoverageComplete']
            diagnosticCoverageReason = $r['diagnosticCoverageReason']
        }
        # AB#7064 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Monitor-native resources sit
        # under their own top-level key rather than being folded into `management`/`opsPosture`,
        # which already carry unrelated meanings (deployments/backup vs derived diagnostic-coverage
        # percentages).
        monitor       = [pscustomobject]@{
            dataCollectionRules     = $r.dataCollectionRules
            dataCollectionEndpoints = $r.dataCollectionEndpoints
            actionGroups            = $r.actionGroups
            autoscaleSettings       = $r.autoscaleSettings
            metricAlertRules        = $r.metricAlertRules
            scheduledQueryRules     = $r.scheduledQueryRules
            activityLogAlertRules   = $r.activityLogAlertRules
            smartDetectorAlertRules = $r.smartDetectorAlertRules
            appInsights                  = $r.appInsights
            workbooks                    = $r.workbooks
            privateLinkScopes            = $r.privateLinkScopes
            workspaceSolutions           = $r.workspaceSolutions
            appInsightsAvailabilityTests = $r.appInsightsAvailabilityTests
        }
        # Per-domain resource data (scalar compliance fields) for the per-category
        # assessments in Epic AB#5056.
        domains       = [pscustomobject]@{
            storage      = [pscustomobject]@{
                storageAccounts = $r.storageAccounts
                snapshots = $r.snapshots; managedDisks = $r.managedDisks
                diskEncryptionSets = $r.diskEncryptionSets
                # AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Storage plumbing.
                edgeHardwareCenterOrders = $r.edgeHardwareCenterOrders
                elasticSanVolumeGroups = $r.elasticSanVolumeGroups
                netAppVolumes = $r.netAppVolumes
                partnerStorageResources = $r.partnerStorageResources
                storageSyncServices = $r.storageSyncServices
                # AB#7087 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Storage coverage-gap
                # close-out.
                managedLustreFilesystems = $r.managedLustreFilesystems
                storageTasks = $r.storageTasks
                storageDiscoveryWorkspaces = $r.storageDiscoveryWorkspaces
                storageMovers = $r.storageMovers
                # AB#9300 phase 4, batch 2 -- one ARM GET per storage account (blob and file
                # service settings). The flags are $true only when a GET of that dataset was
                # answered; read them with [bool] on the hashtable, never as a PSObject property.
                blobServiceProperties = $r.blobServiceProperties
                blobServicePropertiesMeasured = [bool]$r['blobServicePropertiesMeasured']
                blobServicePropertiesComplete = [bool]$r['blobServicePropertiesComplete']
                blobServicePropertiesReason = $r['blobServicePropertiesReason']
                fileServiceProperties = $r.fileServiceProperties
                fileServicePropertiesMeasured = [bool]$r['fileServicePropertiesMeasured']
                fileServicePropertiesComplete = [bool]$r['fileServicePropertiesComplete']
                fileServicePropertiesReason = $r['fileServicePropertiesReason']
                # AB#9300 (depth wiring) -- one ARM GET per blob-capable storage account (lifecycle
                # management policy), reduced to counts per account.
                lifecyclePolicies = $r.lifecyclePolicies
                lifecyclePoliciesMeasured = [bool]$r['lifecyclePoliciesMeasured']
                lifecyclePoliciesComplete = [bool]$r['lifecyclePoliciesComplete']
                lifecyclePoliciesReason = $r['lifecyclePoliciesReason']
            }
            databases    = [pscustomobject]@{
                sqlDatabases = $r.sqlDatabases; sqlServers = $r.sqlServers
                sqlDefenderPricing = $r.sqlDefenderPricing
                # AB#7110 -- Databases plumbing.
                cosmosDbAccounts = $r.cosmosDbAccounts
                mariaDbServers = $r.mariaDbServers
                mySqlServers = $r.mySqlServers
                mySqlFlexibleServers = $r.mySqlFlexibleServers
                postgreSqlFlexibleServers = $r.postgreSqlFlexibleServers
                redisCaches = $r.redisCaches
                sqlManagedInstances = $r.sqlManagedInstances
                sqlManagedInstanceDatabases = $r.sqlManagedInstanceDatabases
                sqlElasticPools = $r.sqlElasticPools
                sqlVirtualMachines = $r.sqlVirtualMachines
                # AB#7090 (Story AB#7071/AB#7059, Feature AB#7069, Epic AB#7099) -- Databases
                # coverage-gap close-out (also folds in AB#7071 -- zero collector anywhere for
                # either type before this).
                documentDbMongoClusters = $r.documentDbMongoClusters
                managedCassandraClusters = $r.managedCassandraClusters
                # AB#9300 phase 4, batch 2 -- one ARM GET per SQL server / Redis Enterprise cluster.
                sqlServerAuditing = $r.sqlServerAuditing
                sqlServerAuditingMeasured = [bool]$r['sqlServerAuditingMeasured']
                sqlServerAuditingComplete = [bool]$r['sqlServerAuditingComplete']
                sqlServerAuditingReason = $r['sqlServerAuditingReason']
                sqlFailoverGroups = $r.sqlFailoverGroups
                sqlFailoverGroupsMeasured = [bool]$r['sqlFailoverGroupsMeasured']
                sqlFailoverGroupsComplete = [bool]$r['sqlFailoverGroupsComplete']
                sqlFailoverGroupsReason = $r['sqlFailoverGroupsReason']
                redisEnterpriseDatabases = $r.redisEnterpriseDatabases
                redisEnterpriseDatabasesMeasured = [bool]$r['redisEnterpriseDatabasesMeasured']
                redisEnterpriseDatabasesComplete = [bool]$r['redisEnterpriseDatabasesComplete']
                redisEnterpriseDatabasesReason = $r['redisEnterpriseDatabasesReason']
                # AB#9300, 3.18.20 -- SQL database and server policies, one ARM GET per database or server.
                sqlBackupShortTerm = $r.sqlBackupShortTerm
                sqlBackupShortTermMeasured = [bool]$r['sqlBackupShortTermMeasured']
                sqlBackupShortTermComplete = [bool]$r['sqlBackupShortTermComplete']
                sqlBackupShortTermReason = $r['sqlBackupShortTermReason']
                sqlBackupLongTerm = $r.sqlBackupLongTerm
                sqlBackupLongTermMeasured = [bool]$r['sqlBackupLongTermMeasured']
                sqlBackupLongTermComplete = [bool]$r['sqlBackupLongTermComplete']
                sqlBackupLongTermReason = $r['sqlBackupLongTermReason']
                sqlTde = $r.sqlTde
                sqlTdeMeasured = [bool]$r['sqlTdeMeasured']
                sqlTdeComplete = [bool]$r['sqlTdeComplete']
                sqlTdeReason = $r['sqlTdeReason']
                sqlFirewallRules = $r.sqlFirewallRules
                sqlFirewallRulesMeasured = [bool]$r['sqlFirewallRulesMeasured']
                sqlFirewallRulesComplete = [bool]$r['sqlFirewallRulesComplete']
                sqlFirewallRulesReason = $r['sqlFirewallRulesReason']
                sqlEncryptionProtector = $r.sqlEncryptionProtector
                sqlEncryptionProtectorMeasured = [bool]$r['sqlEncryptionProtectorMeasured']
                sqlEncryptionProtectorComplete = [bool]$r['sqlEncryptionProtectorComplete']
                sqlEncryptionProtectorReason = $r['sqlEncryptionProtectorReason']
                sqlSecurityAlertPolicies = $r.sqlSecurityAlertPolicies
                sqlSecurityAlertPoliciesMeasured = [bool]$r['sqlSecurityAlertPoliciesMeasured']
                sqlSecurityAlertPoliciesComplete = [bool]$r['sqlSecurityAlertPoliciesComplete']
                sqlSecurityAlertPoliciesReason = $r['sqlSecurityAlertPoliciesReason']
            }
            web          = [pscustomobject]@{
                webApps = $r.webApps
                # AB#9300 phase 4, batch 2 -- one ARM GET per web app (config/web), two for the
                # ftp and scm basic-auth policies.
                webAppConfig = $r.webAppConfig
                webAppConfigMeasured = [bool]$r['webAppConfigMeasured']
                webAppConfigComplete = [bool]$r['webAppConfigComplete']
                webAppConfigReason = $r['webAppConfigReason']
                webAppBasicAuth = $r.webAppBasicAuth
                webAppBasicAuthMeasured = [bool]$r['webAppBasicAuthMeasured']
                webAppBasicAuthComplete = [bool]$r['webAppBasicAuthComplete']
                webAppBasicAuthReason = $r['webAppBasicAuthReason']
                # AB#9300, 3.18.20 -- App Service authentication (authsettingsV2, no secrets), one GET per web app.
                webAppAuth = $r.webAppAuth
                webAppAuthMeasured = [bool]$r['webAppAuthMeasured']
                webAppAuthComplete = [bool]$r['webAppAuthComplete']
                webAppAuthReason = $r['webAppAuthReason']
                # AB#7110 -- Web plumbing.
                appServiceCertificates = $r.appServiceCertificates
                appServiceDomains = $r.appServiceDomains
                appServiceEnvironments = $r.appServiceEnvironments
                appServicePlans = $r.appServicePlans
                communicationServices = $r.communicationServices
                webAppDeploymentSlots = $r.webAppDeploymentSlots
                fluidRelayServers = $r.fluidRelayServers
                notificationHubNamespaces = $r.notificationHubNamespaces
                signalRServices = $r.signalRServices
                springApps = $r.springApps
                staticWebApps = $r.staticWebApps
                webPubSubServices = $r.webPubSubServices
            }
            # openShiftClusters/containerApps/containerAppEnvironments/containerGroups AB#7110.
            containers   = [pscustomobject]@{
                aksClusters = $r.aksClusters; containerRegistries = $r.containerRegistries
                openShiftClusters = $r.openShiftClusters; containerApps = $r.containerApps
                containerAppEnvironments = $r.containerAppEnvironments
                containerGroups = $r.containerGroups
            }
            # keyVaults is the ARM control-plane view of each vault (configuration only). Nothing
            # inside a vault -- secrets, keys, certificates or their metadata -- is ever read.
            security     = [pscustomobject]@{
                keyVaults = $r.keyVaults
                # AB#7110 -- Security plumbing.
                # AB#7089 (Story AB#7071, Feature AB#7069, Epic AB#7099) -- Security
                # coverage-gap close-out.
                attestationProviders = $r.attestationProviders
                appComplianceReports = $r.appComplianceReports
                applicationSecurityGroups = $r.applicationSecurityGroups
                artifactSigningAccounts = $r.artifactSigningAccounts
                cloudHsmClusters = $r.cloudHsmClusters
                confidentialLedgers = $r.confidentialLedgers
                ddosProtectionPlans = $r.ddosProtectionPlans
                entraDomainServices = $r.entraDomainServices
                managedHsms = $r.managedHsms
                sentinelWorkspaces = $r.sentinelWorkspaces
                wafPolicies = $r.wafPolicies
            }
            # AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Identity had no existing
            # canonical domains section; ManagedIds is the only ARG-indexed, non-Graph collector
            # in the Identity(16) coverage gap.
            identity     = [pscustomobject]@{
                managedIdentities = $r.managedIdentities
                # AB#7098 -- Microsoft Entra External ID's default cross-tenant access policy,
                # the first Graph-backed field this section carries. See the collection block
                # above for the -Scope 'ArmOnly' gate and the Collected-flag failure contract.
                externalIdentitiesPolicy = $externalIdentitiesPolicy
                # Entra Conditional Access and directory roles -- the identity controls that
                # govern access to Azure. See the collection block above.
                conditionalAccess = $conditionalAccess
                directoryRoles = $directoryRoles
            }
            # mlWorkspaces/searchServices (AB#6818) are the custom-build and grounding-pipeline
            # halves of the AI workload assessment that cognitiveAccounts alone doesn't cover.
            ai           = [pscustomobject]@{
                cognitiveAccounts = $r.cognitiveAccounts
                mlWorkspaces      = $r.mlWorkspaces
                searchServices    = $r.searchServices
                # AB#7086 (folds in AB#7071) -- AI + Machine Learning coverage-gap close-out.
                videoIndexerAccounts        = $r.videoIndexerAccounts
                healthBots                   = $r.healthBots
                planetaryComputerGeoCatalogs = $r.planetaryComputerGeoCatalogs
            }
            hybrid       = [pscustomobject]@{
                arcServers = $r.arcServers; arcExtensions = $r.arcExtensions
                azureLocalClusters = $r.azureLocalClusters
                # logicalNetworks (AB#6819) — WAF-AVD-SE-04 network-isolation evidence.
                # AB#6803 (Feature AB#6747, Epic AB#6454) — Azure Local WAF review support.
                # logicalNetworks is ARG-indexed and always populated on a normal collect.
                # arcSites / azureLocalVirtualMachineInstances are the two collectors AB#6801/
                # AB#6802 re-sourced off ARM REST (Resource Graph does not index either type) --
                # they are ONLY populated when the caller opts into -IncludeAzureLocalArm, and are
                # empty arrays otherwise. `manifests/assessments.psd1`'s 'WAF: Azure Local' entry
                # gates its own menu visibility on these two paths being non-empty for exactly
                # that reason: an empty array here can mean "collected, tenant has none" OR
                # "never asked Azure", and only the caller who set the switch knows which.
                logicalNetworks = $r.logicalNetworks
                arcSites = $r.arcSites
                arcSitesComplete = [bool]$r['arcSitesComplete']
                arcSitesReason = $r['arcSitesReason']
                azureLocalVirtualMachineInstances = $r.azureLocalVirtualMachineInstances
                # AB#7061 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- Azure Local child
                # resources. All nine are ordinary ARG-indexed types (see the $q declaration
                # above), always populated on a normal collect, same as arcServers/
                # azureLocalClusters/logicalNetworks -- no -IncludeAzureLocalArm gate needed.
                customLocations = $r.customLocations
                arcDataControllers = $r.arcDataControllers
                arcGateways = $r.arcGateways
                arcKubernetes = $r.arcKubernetes
                arcResourceBridge = $r.arcResourceBridge
                arcSqlManagedInstances = $r.arcSqlManagedInstances
                arcSqlServers = $r.arcSqlServers
                galleryImages = $r.galleryImages
                marketplaceGalleryImages = $r.marketplaceGalleryImages
                storageContainers = $r.storageContainers
                # AB#9300, 3.18.20 -- Azure Local cluster update summaries, security settings and Arc settings.
                azureLocalUpdateSummaries = $r.azureLocalUpdateSummaries
                azureLocalUpdateSummariesMeasured = [bool]$r['azureLocalUpdateSummariesMeasured']
                azureLocalUpdateSummariesComplete = [bool]$r['azureLocalUpdateSummariesComplete']
                azureLocalUpdateSummariesReason = $r['azureLocalUpdateSummariesReason']
                azureLocalSecuritySettings = $r.azureLocalSecuritySettings
                azureLocalSecuritySettingsMeasured = [bool]$r['azureLocalSecuritySettingsMeasured']
                azureLocalSecuritySettingsComplete = [bool]$r['azureLocalSecuritySettingsComplete']
                azureLocalSecuritySettingsReason = $r['azureLocalSecuritySettingsReason']
                azureLocalArcSettings = $r.azureLocalArcSettings
                azureLocalArcSettingsMeasured = [bool]$r['azureLocalArcSettingsMeasured']
                azureLocalArcSettingsComplete = [bool]$r['azureLocalArcSettingsComplete']
                azureLocalArcSettingsReason = $r['azureLocalArcSettingsReason']
            }
            # AB#9300, 3.18.19 -- the CHILDREN of Azure VMware Solution private clouds, which Resource
            # Graph does not index (the private clouds themselves are `compute.privateClouds`). Item
            # rows for clusters / datastores / placementPolicies / maintenances, one summary row per
            # private cloud for the rest; every dataset has a `...Measured` flag that is $true only
            # when a GET of it was answered. Read the flags with [bool] on the hashtable.
            avs          = [pscustomobject]@{
                clusters = $r.avsClusters
                clustersMeasured = [bool]$r['avsClustersMeasured']
                clustersComplete = [bool]$r['avsClustersComplete']
                clustersReason = $r['avsClustersReason']
                datastores = $r.avsDatastores
                datastoresMeasured = [bool]$r['avsDatastoresMeasured']
                datastoresComplete = [bool]$r['avsDatastoresComplete']
                datastoresReason = $r['avsDatastoresReason']
                placementPolicies = $r.avsPlacementPolicies
                placementPoliciesMeasured = [bool]$r['avsPlacementPoliciesMeasured']
                placementPoliciesComplete = [bool]$r['avsPlacementPoliciesComplete']
                placementPoliciesReason = $r['avsPlacementPoliciesReason']
                addons = $r.avsAddons
                addonsMeasured = [bool]$r['avsAddonsMeasured']
                addonsComplete = [bool]$r['avsAddonsComplete']
                addonsReason = $r['avsAddonsReason']
                globalReachConnections = $r.avsGlobalReachConnections
                globalReachConnectionsMeasured = [bool]$r['avsGlobalReachConnectionsMeasured']
                globalReachConnectionsComplete = [bool]$r['avsGlobalReachConnectionsComplete']
                globalReachConnectionsReason = $r['avsGlobalReachConnectionsReason']
                authorizations = $r.avsAuthorizations
                authorizationsMeasured = [bool]$r['avsAuthorizationsMeasured']
                authorizationsComplete = [bool]$r['avsAuthorizationsComplete']
                authorizationsReason = $r['avsAuthorizationsReason']
                cloudLinks = $r.avsCloudLinks
                cloudLinksMeasured = [bool]$r['avsCloudLinksMeasured']
                cloudLinksComplete = [bool]$r['avsCloudLinksComplete']
                cloudLinksReason = $r['avsCloudLinksReason']
                segments = $r.avsSegments
                segmentsMeasured = [bool]$r['avsSegmentsMeasured']
                segmentsComplete = [bool]$r['avsSegmentsComplete']
                segmentsReason = $r['avsSegmentsReason']
                dhcpConfigurations = $r.avsDhcpConfigurations
                dhcpConfigurationsMeasured = [bool]$r['avsDhcpConfigurationsMeasured']
                dhcpConfigurationsComplete = [bool]$r['avsDhcpConfigurationsComplete']
                dhcpConfigurationsReason = $r['avsDhcpConfigurationsReason']
                dnsServices = $r.avsDnsServices
                dnsServicesMeasured = [bool]$r['avsDnsServicesMeasured']
                dnsServicesComplete = [bool]$r['avsDnsServicesComplete']
                dnsServicesReason = $r['avsDnsServicesReason']
                gateways = $r.avsGateways
                gatewaysMeasured = [bool]$r['avsGatewaysMeasured']
                gatewaysComplete = [bool]$r['avsGatewaysComplete']
                gatewaysReason = $r['avsGatewaysReason']
                iscsiPaths = $r.avsIscsiPaths
                iscsiPathsMeasured = [bool]$r['avsIscsiPathsMeasured']
                iscsiPathsComplete = [bool]$r['avsIscsiPathsComplete']
                iscsiPathsReason = $r['avsIscsiPathsReason']
                maintenances = $r.avsMaintenances
                maintenancesMeasured = [bool]$r['avsMaintenancesMeasured']
                maintenancesComplete = [bool]$r['avsMaintenancesComplete']
                maintenancesReason = $r['avsMaintenancesReason']
            }
            # AB#9300, 3.18.20 -- Azure Front Door Standard / Premium: the origin groups, origins, endpoints, routes,
            # custom domains and security policies of each profile (the profiles themselves are networking.cdnProfiles).
            # Item rows keyed by profileId, each with a ...Measured flag that is $true only when a GET of it was
            # answered. Read the flags with [bool] on the hashtable.
            afd          = [pscustomobject]@{
                originGroups = $r.afdOriginGroups
                originGroupsMeasured = [bool]$r['afdOriginGroupsMeasured']
                originGroupsComplete = [bool]$r['afdOriginGroupsComplete']
                originGroupsReason = $r['afdOriginGroupsReason']
                origins = $r.afdOrigins
                originsMeasured = [bool]$r['afdOriginsMeasured']
                originsComplete = [bool]$r['afdOriginsComplete']
                originsReason = $r['afdOriginsReason']
                endpoints = $r.afdEndpoints
                endpointsMeasured = [bool]$r['afdEndpointsMeasured']
                endpointsComplete = [bool]$r['afdEndpointsComplete']
                endpointsReason = $r['afdEndpointsReason']
                routes = $r.afdRoutes
                routesMeasured = [bool]$r['afdRoutesMeasured']
                routesComplete = [bool]$r['afdRoutesComplete']
                routesReason = $r['afdRoutesReason']
                customDomains = $r.afdCustomDomains
                customDomainsMeasured = [bool]$r['afdCustomDomainsMeasured']
                customDomainsComplete = [bool]$r['afdCustomDomainsComplete']
                customDomainsReason = $r['afdCustomDomainsReason']
                securityPolicies = $r.afdSecurityPolicies
                securityPoliciesMeasured = [bool]$r['afdSecurityPoliciesMeasured']
                securityPoliciesComplete = [bool]$r['afdSecurityPoliciesComplete']
                securityPoliciesReason = $r['afdSecurityPoliciesReason']
            }
            integration  = [pscustomobject]@{
                eventHubNamespaces = $r.eventHubNamespaces; apiManagement = $r.apiManagement
                serviceBusNamespaces = $r.serviceBusNamespaces
                # AB#9300 phase 4 -- Event Grid topics, domains and namespaces.
                eventGrid = $r.eventGrid
                # AB#9300 phase 4, batch 2 -- one ARM GET per non-Basic Event Hubs namespace.
                eventHubGeoDr = $r.eventHubGeoDr
                eventHubGeoDrMeasured = [bool]$r['eventHubGeoDrMeasured']
                eventHubGeoDrComplete = [bool]$r['eventHubGeoDrComplete']
                eventHubGeoDrReason = $r['eventHubGeoDrReason']
                # AB#9300, 3.18.20 -- Event Hubs and Service Bus network rule sets, authorization rules and entities, and API
                # Management's global policy, APIs and named values.
                eventHubNetworkRuleSets = $r.eventHubNetworkRuleSets
                eventHubNetworkRuleSetsMeasured = [bool]$r['eventHubNetworkRuleSetsMeasured']
                eventHubNetworkRuleSetsComplete = [bool]$r['eventHubNetworkRuleSetsComplete']
                eventHubNetworkRuleSetsReason = $r['eventHubNetworkRuleSetsReason']
                eventHubAuthorization = $r.eventHubAuthorization
                eventHubAuthorizationMeasured = [bool]$r['eventHubAuthorizationMeasured']
                eventHubAuthorizationComplete = [bool]$r['eventHubAuthorizationComplete']
                eventHubAuthorizationReason = $r['eventHubAuthorizationReason']
                eventHubEntities = $r.eventHubEntities
                eventHubEntitiesMeasured = [bool]$r['eventHubEntitiesMeasured']
                eventHubEntitiesComplete = [bool]$r['eventHubEntitiesComplete']
                eventHubEntitiesReason = $r['eventHubEntitiesReason']
                serviceBusNetworkRuleSets = $r.serviceBusNetworkRuleSets
                serviceBusNetworkRuleSetsMeasured = [bool]$r['serviceBusNetworkRuleSetsMeasured']
                serviceBusNetworkRuleSetsComplete = [bool]$r['serviceBusNetworkRuleSetsComplete']
                serviceBusNetworkRuleSetsReason = $r['serviceBusNetworkRuleSetsReason']
                serviceBusAuthorization = $r.serviceBusAuthorization
                serviceBusAuthorizationMeasured = [bool]$r['serviceBusAuthorizationMeasured']
                serviceBusAuthorizationComplete = [bool]$r['serviceBusAuthorizationComplete']
                serviceBusAuthorizationReason = $r['serviceBusAuthorizationReason']
                serviceBusQueues = $r.serviceBusQueues
                serviceBusQueuesMeasured = [bool]$r['serviceBusQueuesMeasured']
                serviceBusQueuesComplete = [bool]$r['serviceBusQueuesComplete']
                serviceBusQueuesReason = $r['serviceBusQueuesReason']
                serviceBusTopics = $r.serviceBusTopics
                serviceBusTopicsMeasured = [bool]$r['serviceBusTopicsMeasured']
                serviceBusTopicsComplete = [bool]$r['serviceBusTopicsComplete']
                serviceBusTopicsReason = $r['serviceBusTopicsReason']
                apimGlobalPolicy = $r.apimGlobalPolicy
                apimGlobalPolicyMeasured = [bool]$r['apimGlobalPolicyMeasured']
                apimGlobalPolicyComplete = [bool]$r['apimGlobalPolicyComplete']
                apimGlobalPolicyReason = $r['apimGlobalPolicyReason']
                apimApis = $r.apimApis
                apimApisMeasured = [bool]$r['apimApisMeasured']
                apimApisComplete = [bool]$r['apimApisComplete']
                apimApisReason = $r['apimApisReason']
                apimNamedValues = $r.apimNamedValues
                apimNamedValuesMeasured = [bool]$r['apimNamedValuesMeasured']
                apimNamedValuesComplete = [bool]$r['apimNamedValuesComplete']
                apimNamedValuesReason = $r['apimNamedValuesReason']
            }
            iot          = [pscustomobject]@{
                iotHubs = $r.iotHubs; dpsInstances = $r.dpsInstances
                digitalTwinsInstances = $r.digitalTwinsInstances
                # AB#7083 -- Azure IoT Operations (Arc-enabled Kubernetes IoT workload).
                iotOperationsInstances = $r.iotOperationsInstances
            }
            migration    = [pscustomobject]@{
                migrateProjects = $r.migrateProjects
                migrationServices = $r.migrationServices
                discoverySites = $r.discoverySites
            }
            # databricksWorkspaces/dataExplorerClusters/streamAnalyticsJobs AB#7110.
            # analysisServicesServers/dataFactories/dataShareAccounts/hdInsightClusters/
            # powerBIEmbeddedCapacities/fabricCapacities AB#7082.
            analytics    = [pscustomobject]@{
                synapseWorkspaces = $r.synapseWorkspaces; purviewAccounts = $r.purviewAccounts
                databricksWorkspaces = $r.databricksWorkspaces
                dataExplorerClusters = $r.dataExplorerClusters
                streamAnalyticsJobs = $r.streamAnalyticsJobs
                analysisServicesServers = $r.analysisServicesServers
                dataFactories = $r.dataFactories
                dataShareAccounts = $r.dataShareAccounts
                hdInsightClusters = $r.hdInsightClusters
                powerBIEmbeddedCapacities = $r.powerBIEmbeddedCapacities
                fabricCapacities = $r.fabricCapacities
            }
            # AB#6792/#6793/#6794 -- policyInitiatives is always populated (free, see above);
            # policyComplianceStates is only non-empty when -IncludePolicyCompliance was set.
            management   = [pscustomobject]@{
                policyComplianceStates = $policyComplianceStates
                policyInitiatives      = $policyInitiatives
            }
        }
        advisor       = @()
        # ---- AB#6826/AB#6827 (Feature AB#6749) -- stubs the ARM-sourced half of each domain.
        # `available`/`costRows`/`anomalies`/`blockedSubscriptions` (finops) and
        # `available`/`attempted`/`projects`/`pipelines`/`repositories`/`serviceConnections`/
        # `agentPools` (devops) are the billing-/DevOps-access-gated halves, filled by
        # Import-ScoutCostInventory / Import-ScoutDevOpsCapability when those ingestors run --
        # a caller that never invokes them (a rule set neither -Assessment entry needs) still
        # gets a well-formed, empty object rather than a missing key that throws under
        # StrictMode.
        finops        = [pscustomobject]@{
            available = $false; complete = $false; reason = 'Cost data was not read in this collect: no cost ingest ran.'
            costRows = @(); anomalies = @(); blockedSubscriptions = @()
            reservations = $r.reservations; reservationRecommendations = @()
        }
        devops        = [pscustomobject]@{
            available = $false; attempted = $false
            projects = @(); pipelines = @(); repositories = @(); serviceConnections = @(); agentPools = @()
            managedPools = $r.managedDevOpsPools; devCenters = $r.devCenters
            loadTesting = $r.loadTesting; chaosExperiments = $r.chaosExperiments
            playwrightTesting = $r.playwrightTesting
            # AB#7110 (Story AB#7059, Feature AB#7069, Epic AB#7099) -- DevOps plumbing.
            apiConnections = $r.apiConnections
            appConfigurationStores = $r.appConfigurationStores
            deploymentEnvironmentTypes = $r.deploymentEnvironmentTypes
            devBoxPools = $r.devBoxPools
            devCenterNetworkConnections = $r.devCenterNetworkConnections
            devTestLabs = $r.devTestLabs
            labServicesLabs = $r.labServicesLabs
            # AB#7084 -- Azure Managed Grafana coverage-gap collector.
            managedGrafana = $r.managedGrafana
        }
        _meta         = [pscustomobject]@{
            generatedOn = (Get-Date).ToString('o'); scope = $Scope
            categories = $Categories; managementGroupId = $ManagementGroupId
            collectionHealth = @($rawCollectionHealth)
        }
    }

    # ---- issue #104: partly-read data in collection health, and the typed queries that did not answer -------------------
    # One row per dataset that was asked about and not read in full: how many scopes were asked, answered and failed
    # (counts and the dataset name -- never a resource name or an id) and what that does to the checks that read it. Status
    # is 'Partial', never 'Unavailable': the rest of the collect is sound and must still score, and the provenance check on a
    # saved collect refuses only Unavailable/Failed rows.
    function New-ScoutPartialHealthRow {
        param([string] $Dataset, [string] $Source, [int] $Asked, [int] $Answered, [int] $Failed, [string] $Reason)
        [pscustomobject]@{
            Dataset = $Dataset; Source = $Source; Operation = 'Read every scope'; Status = 'Partial'
            Reason = $Reason; ScopesAsked = $Asked; ScopesAnswered = $Answered; ScopesFailed = $Failed
            ResourceTypes = @(); Collectors = @()
        }
    }
    $partialHealth = [System.Collections.Generic.List[object]]::new()
    foreach ($sweepRecord in @($r['sweepCompleteness'])) {
        if ($null -eq $sweepRecord -or $sweepRecord.Complete -or $sweepRecord.Asked -le 0) { continue }
        if (($sweepRecord.Failed + $sweepRecord.NotApplicable + $sweepRecord.ViaUnread) -le 0) { continue }
        $partialHealth.Add((New-ScoutPartialHealthRow -Dataset $sweepRecord.Dataset -Source 'Data completeness' -Asked $sweepRecord.Asked `
                    -Answered $sweepRecord.Answered -Failed ($sweepRecord.Failed + $sweepRecord.NotApplicable) -Reason ([string]$sweepRecord.Reason)))
    }
    # The raw pass already wrote governance rows into its own collection health; only a collect that read governance
    # another way (the typed path) needs them added here.
    $governanceRowsSeen = @($rawCollectionHealth | Where-Object { $_.PSObject.Properties['Source'] -and [string]$_.Source -eq 'Data completeness' } |
            ForEach-Object { [string]$_.Dataset })
    foreach ($governanceRecord in @($rawGovernance.completeness)) {
        if ($null -eq $governanceRecord -or $governanceRecord.Available -or $governanceRecord.Asked -le 0) { continue }
        if ($governanceRowsSeen -contains [string]$governanceRecord.Label) { continue }
        $partialHealth.Add((New-ScoutPartialHealthRow -Dataset ([string]$governanceRecord.Label) -Source 'Data completeness' -Asked $governanceRecord.Asked `
                    -Answered $governanceRecord.Answered -Failed $governanceRecord.Failed -Reason ([string]$governanceRecord.Reason)))
    }
    if ($defenderFailed -gt 0) {
        $partialHealth.Add((New-ScoutPartialHealthRow -Dataset 'Defender plans' -Source 'Data completeness' -Asked $defenderSummary.Asked `
                    -Answered $defenderSummary.Answered -Failed $defenderSummary.Failed -Reason ([string]$defenderSummary.Reason)))
    }

    # The dataset paths a typed query feeds: every property in the collect whose name is the query key. A name that
    # appears in two places (wafPolicies, applicationSecurityGroups) is listed at both.
    function Get-ScoutCollectLeafPath {
        param($Node, [string] $LeafName, [string] $Prefix = '', [int] $Depth = 0)
        if ($null -eq $Node -or $Depth -gt 4 -or $Node -is [string] -or $Node -is [System.Collections.IEnumerable]) { return }
        foreach ($property in $Node.PSObject.Properties) {
            if ($property.Name -in @('_meta', 'discovery', 'entraResources', '_reportInventory')) { continue }
            $childPath = if ($Prefix) { "$Prefix.$($property.Name)" } else { [string]$property.Name }
            if ($property.Name -ieq $LeafName) { $childPath }
            elseif ($property.Value -is [System.Management.Automation.PSCustomObject]) {
                Get-ScoutCollectLeafPath -Node $property.Value -LeafName $LeafName -Prefix $childPath -Depth ($Depth + 1)
            }
        }
    }
    $failedQueryRecords = @(
        foreach ($queryFailure in @($queryFailures | Group-Object Key | ForEach-Object { $_.Group | Select-Object -First 1 })) {
            $leafPaths = @(Get-ScoutCollectLeafPath -Node $collect -LeafName ([string]$queryFailure.Key))
            $partialHealth.Add((New-ScoutPartialHealthRow -Dataset ([string]$queryFailure.Key) -Source 'Resource Graph query' -Asked $queryFailure.Asked `
                        -Answered ($queryFailure.Asked - $queryFailure.Failed) -Failed $queryFailure.Failed -Reason ([string]$queryFailure.Reason)))
            [pscustomobject]@{
                Key = [string]$queryFailure.Key; Paths = @($leafPaths); Asked = $queryFailure.Asked; Failed = $queryFailure.Failed
                Reason = [string]$queryFailure.Reason
            }
        }
    )
    $collect._meta.collectionHealth = @($rawCollectionHealth) + @($partialHealth)
    $collect._meta | Add-Member -NotePropertyName failedQueries -NotePropertyValue @($failedQueryRecords) -Force

    # ---- Advisor, from this function's own raw pass (issue #102) ----
    # Attached only when the raw pass was asked for it AND answered completely. Any 'Advisories'
    # health row means a batch of subscriptions did not answer, so the rows would be a partial set
    # and the ingest falls back to its explicitly-incomplete source instead (Import-AdvisorScores:
    # advisorAvailable stays $false, every Advisor-dependent rule reads Not assessed). An empty but
    # complete answer is a complete answer: zero open recommendations is a finding, not a gap.
    if ($IncludeAdvisories -and -not $FromInventory -and $rawInventory -and $rawInventory.PSObject.Properties['Advisories']) {
        $advisorHealth = @($rawCollectionHealth | Where-Object {
                $_.PSObject.Properties['Dataset'] -and [string]$_.Dataset -eq 'Advisories' -and
                $_.PSObject.Properties['Status'] -and [string]$_.Status -in @('Unavailable', 'Failed')
            })
        if ($advisorHealth.Count -eq 0) {
            if (-not (Get-Command Import-AdvisorScores -ErrorAction SilentlyContinue)) {
                . (Join-Path (Split-Path $PSScriptRoot -Parent) 'ingest/Import-AdvisorScores.ps1')
            }
            $collect = Import-AdvisorScores -Collect $collect -FromInventory @($rawInventory.Advisories | Where-Object { $null -ne $_ })
        }
    }
    return $collect
}
