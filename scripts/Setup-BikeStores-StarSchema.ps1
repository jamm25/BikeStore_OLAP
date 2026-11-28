<#
.SYNOPSIS
Creates, loads, and validates the physical BikeStoresDW star schema for SSAS.
.DESCRIPTION
Requires the existing BikeStores sample database and Windows authentication.
Runs SQL scripts 05, 06, and 07 with sqlcmd; no Python or CSV files are used.
Script 06 refreshes only the seven project-owned warehouse tables inside a
transaction. Source BikeStores rows are read only. Any SQL error stops this run.
.EXAMPLE
& .\scripts\Setup-BikeStores-StarSchema.ps1
.EXAMPLE
& .\scripts\Setup-BikeStores-StarSchema.ps1 -ValidateOnly
#>
[CmdletBinding()]
param(
    [string]$SqlInstance = 'lpc:.\SQLEXPRESS',
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$sqlcmd = Get-Command sqlcmd -CommandType Application -ErrorAction SilentlyContinue
if ($null -eq $sqlcmd) {
    throw 'sqlcmd was not found. Install the Microsoft SQL Server command-line tools or run SQL scripts 05, 06, and 07 in SSMS.'
}

$scriptNames = if ($ValidateOnly) {
    @('07_validate_star_schema.sql')
}
else {
    @('05_create_star_schema.sql', '06_load_star_schema.sql', '07_validate_star_schema.sql')
}
$scriptPaths = @($scriptNames | ForEach-Object { Join-Path $root ('database\' + $_) })
foreach ($path in $scriptPaths) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required SQL script was not found: $path"
    }
}

foreach ($path in $scriptPaths) {
    Write-Output ('Running ' + [IO.Path]::GetFileName($path) + ' ...')
    & $sqlcmd.Source -S $SqlInstance -E -C -b -r 1 -l 15 -f 65001 -i $path -W -w 220
    if ($LASTEXITCODE -ne 0) {
        throw ('Stopped because ' + [IO.Path]::GetFileName($path) + ' failed. Check the SQL error above; later scripts were not run.')
    }
}

if ($ValidateOnly) {
    Write-Output 'Warehouse validation passed.'
}
else {
    Write-Output 'BikeStoresDW is ready. Open olap\BikeStoresOLAP.sln in Visual Studio with Microsoft Analysis Services Projects.'
    Write-Output 'Configure the SSAS Multidimensional deployment server before Deploy/Process. The relational SQL Server instance is a separate connection.'
}
