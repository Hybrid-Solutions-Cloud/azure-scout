#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.Synopsis
Reads one '/'-delimited segment out of an Azure resource id, safely under StrictMode.

.DESCRIPTION
Several declarative collectors pull a name out of a related resource's id with
a FIXED index -- `$data.networkSecurityGroup.id.split('/')[8]` for the NSG name,
`$1.MANAGEDBY.split('/')[8]` for the VM a disk is attached to, `($_.id -split '/')[10]` for a
subnet -- because the canonical resource id

    /subscriptions/{s}/resourceGroups/{rg}/providers/{Namespace}/{type}/{name}
     0  1           2  3               4  5         6           7      8

puts the name at index 8.

Plenty of real ids are shorter than that. A subscription-scoped id (a Defender or Security
assessment with no resource target, a subscription-level policy assignment) has five or six
segments; a `managedBy` can be a bare resource group id. Under Set-StrictMode -Version Latest an
out-of-range array index THROWS

    Index was outside the bounds of the array.

where without StrictMode it quietly returns $null (AB#5671) -- so the collectors were written
against the quiet behaviour and crash under the strict one. That is the third of the three
StrictMode defect classes in the collectors, alongside the absent-property read
(Get-AZSCSafeProperty) and the empty-collection member enumeration (Get-AZSCCollectedValue).

This function returns $null for an out-of-range index, a $null/empty id, or a non-string id,
which is exactly what the unguarded expression produced with StrictMode off. Nothing about a
collector's output changes for an id that IS long enough.

.PARAMETER Id
The resource id to split. $null, empty and non-string values are accepted and return $null.

.PARAMETER Index
The zero-based segment index. 8 is the resource name in a canonical resource id.

.OUTPUTS
The segment at that index, or $null if the id has too few segments.

.EXAMPLE
Get-AZSCIdSegment -Id $data.networkSecurityGroup.id -Index 8

.EXAMPLE
# The guarded form of ($_.id -split '/')[10] -- a subnet name.
Get-AZSCIdSegment -Id $_.id -Index 10

.COMPONENT
This PowerShell Module is part of Azure Scout (AZSC).
#>
function Get-AZSCIdSegment {
    [CmdletBinding()]
    Param(
        [Parameter(Position = 0, ValueFromPipeline)]
        [AllowNull()]
        [AllowEmptyString()]
        $Id,

        [Parameter(Mandatory, Position = 1)]
        [int]$Index
    )

    process {
        if ($null -eq $Id) { return $null }

        # A member-enumeration result can arrive here as an array of ids; [string] on it matches
        # what the unguarded `$array.split('/')` chain degenerated to rather than inventing a new
        # answer, and the single-id case (every real caller) is unaffected.
        $Text = [string]$Id
        if ([string]::IsNullOrEmpty($Text)) { return $null }

        $Segments = @($Text -split '/')
        if ($Index -lt 0 -or $Index -ge $Segments.Count) { return $null }

        return $Segments[$Index]
    }
}

# --- Resource lookups for collectors, indexed once per resource list (#110) ------------------------
#
# Twenty-one collectors looked up a related row inside their per-row loop with
#     $Resources | Where-Object { $_.id -eq $1.PARENTID }
#     $Resources | Where-Object { $_.TYPE -eq 'AZSC/Operational/VirtualMachine' -and $_.id -eq $1.id }
# which tests every resource in the run once per row. On a 90-subscription tenant (281,529 rows)
# Compute/VirtualMachine took 45 minutes for 135 VMs. These helpers index the list once (by id, by
# type, and by type + id) and answer each lookup from the index, returning the same rows in the same
# order the Where-Object scan returned. The comparison is the one -eq made: case-insensitive. A null
# or empty id is answered by the original scan, so even that edge behaves exactly as before.

$script:AZSCResourceLookup = $null

function Get-AZSCResourceLookup {
    <#
    .SYNOPSIS
        The id / type index of a resource list, built once and reused while the list is the same object.
    #>
    [CmdletBinding()]
    param([AllowNull()] $Resources)

    $source = if ($Resources -is [psobject]) { $Resources.psobject.BaseObject } else { $Resources }
    $cached = $script:AZSCResourceLookup
    if ($null -ne $cached -and [object]::ReferenceEquals($cached.Source, $source) -and $cached.Count -eq @($source).Count) {
        return $cached
    }
    $byId = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $byType = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $byTypeId = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $count = 0
    foreach ($resource in @($source)) {
        $count++
        if ($null -eq $resource) { continue }
        $properties = $resource.psobject.Properties
        $idProperty = $properties['id']
        $typeProperty = $properties['TYPE']
        $id = if ($null -ne $idProperty -and $idProperty.Value -is [string]) { [string]$idProperty.Value } else { $null }
        $type = if ($null -ne $typeProperty -and $typeProperty.Value -is [string]) { [string]$typeProperty.Value } else { $null }
        $list = $null
        if (-not [string]::IsNullOrEmpty($id)) {
            if (-not $byId.TryGetValue($id, [ref]$list)) { $list = [System.Collections.Generic.List[object]]::new(); $byId[$id] = $list }
            $list.Add($resource)
        }
        if (-not [string]::IsNullOrEmpty($type)) {
            if (-not $byType.TryGetValue($type, [ref]$list)) { $list = [System.Collections.Generic.List[object]]::new(); $byType[$type] = $list }
            $list.Add($resource)
            if (-not [string]::IsNullOrEmpty($id)) {
                $typeIdKey = "$type|$id"
                if (-not $byTypeId.TryGetValue($typeIdKey, [ref]$list)) { $list = [System.Collections.Generic.List[object]]::new(); $byTypeId[$typeIdKey] = $list }
                $list.Add($resource)
            }
        }
    }
    $script:AZSCResourceLookup = [pscustomobject]@{ Source = $source; Count = $count; ById = $byId; ByType = $byType; ByTypeId = $byTypeId }
    return $script:AZSCResourceLookup
}

function Find-AZSCResource {
    <#
    .SYNOPSIS
        The rows of $Resources whose id equals Id (and, with -Type, whose TYPE equals Type), in list order.
    .DESCRIPTION
        Same rows, same order as `$Resources | Where-Object { $_.id -eq $Id }` (or
        `{ $_.TYPE -eq $Type -and $_.id -eq $Id }`), answered from an index built once per list.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()] $Resources,
        [AllowNull()] $Id,
        [AllowNull()][string] $Type
    )

    if ($Id -isnot [string] -or [string]::IsNullOrEmpty($Id)) {
        # The rare edge (a row with no parent id): the original scan, so it behaves exactly as before --
        # under the collectors' rules (StrictMode off), where a row without an id property reads $null.
        Set-StrictMode -Off
        if ($Type) { return @($Resources | Where-Object { $_.TYPE -eq $Type -and $_.id -eq $Id }) }
        return @($Resources | Where-Object { $_.id -eq $Id })
    }
    $lookup = Get-AZSCResourceLookup -Resources $Resources
    $list = $null
    $found = if ($Type) { $lookup.ByTypeId.TryGetValue("$Type|$Id", [ref]$list) } else { $lookup.ById.TryGetValue($Id, [ref]$list) }
    if (-not $found) { return @() }
    return $list.ToArray()
}

function Get-AZSCResourcesOfType {
    <#
    .SYNOPSIS
        The rows of $Resources whose TYPE equals Type, in list order -- the same rows as
        `$Resources | Where-Object { $_.TYPE -eq $Type }`, from an index built once per list.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Returns the set of resources of one type.')]
    [CmdletBinding()]
    param(
        [AllowNull()] $Resources,
        [Parameter(Mandatory)][string] $Type
    )

    $lookup = Get-AZSCResourceLookup -Resources $Resources
    $list = $null
    if (-not $lookup.ByType.TryGetValue($Type, [ref]$list)) { return @() }
    return $list.ToArray()
}
