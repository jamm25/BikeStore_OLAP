<#
.SYNOPSIS
Validates the saved SSAS designer files offline with Microsoft AMO.
.DESCRIPTION
Reassembles .database/.ds/.dsv/.dim/.cube/.partitions from the .dwproj manifest,
deserializes the saved model and validates its bindings and cube structure.
Does not connect to SQL Server, deploy metadata or process source data.
#>
[CmdletBinding()]
param(
    [string]$AmoDirectory = 'C:\Program Files\Microsoft SQL Server Management Studio 22\Release\Common7\IDE',
    [string]$ProjectDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'olap\BikeStoresOLAP')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
foreach ($name in @('Microsoft.AnalysisServices.Core.dll', 'Microsoft.AnalysisServices.dll')) {
    $assemblyPath = Join-Path $AmoDirectory $name
    if (-not (Test-Path -LiteralPath $assemblyPath)) { throw "AMO assembly not found: $assemblyPath" }
    [void][Reflection.Assembly]::LoadFrom($assemblyPath)
}
$namespace = 'http://schemas.microsoft.com/analysisservices/2003/engine'
[xml]$manifest = [IO.File]::ReadAllText((Join-Path $ProjectDirectory 'BikeStoresOLAP.dwproj'))

function Read-ManifestFile {
    param([string]$RelativePath)
    $path = Join-Path $ProjectDirectory $RelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Manifest file not found: $RelativePath" }
    return ,([xml][IO.File]::ReadAllText($path))
}

$document = Read-ManifestFile $manifest.Project.Database.FullPath
$dbns = New-Object Xml.XmlNamespaceManager($document.NameTable)
$dbns.AddNamespace('a', $namespace)
foreach ($collectionName in @('DataSources', 'DataSourceViews', 'Dimensions', 'Cubes')) {
    $collection = $document.SelectSingleNode('/a:Database/a:' + $collectionName, $dbns)
    if ($null -eq $collection) {
        $collection = $document.CreateElement($collectionName, $namespace)
        [void]$document.DocumentElement.AppendChild($collection)
    }
    foreach ($item in $manifest.Project.$collectionName.ProjectItem) {
        $itemDocument = Read-ManifestFile $item.FullPath
        if ($collectionName -eq 'Cubes') {
            $cubens = New-Object Xml.XmlNamespaceManager($itemDocument.NameTable)
            $cubens.AddNamespace('a', $namespace)
            foreach ($dependency in $item.Dependencies.ProjectItem) {
                $partitionDocument = Read-ManifestFile $dependency.FullPath
                $partns = New-Object Xml.XmlNamespaceManager($partitionDocument.NameTable)
                $partns.AddNamespace('a', $namespace)
                if ($partitionDocument.Cube.ID -ne $itemDocument.Cube.ID) { throw 'Cube and partition file IDs differ.' }
                foreach ($partitionGroup in $partitionDocument.SelectNodes('/a:Cube/a:MeasureGroups/a:MeasureGroup', $partns)) {
                    $matches = @($itemDocument.SelectNodes('/a:Cube/a:MeasureGroups/a:MeasureGroup', $cubens) | Where-Object { $_.ID -eq $partitionGroup.ID })
                    if ($matches.Count -ne 1) { throw "Partition group not found in cube: $($partitionGroup.ID)" }
                    if ($null -ne $matches[0].SelectSingleNode('a:Partitions', $cubens)) { throw 'Duplicate partition definitions in .cube and .partitions.' }
                    [void]$matches[0].AppendChild($itemDocument.ImportNode($partitionGroup.SelectSingleNode('a:Partitions', $partns), $true))
                }
            }
        }
        [void]$collection.AppendChild($document.ImportNode($itemDocument.DocumentElement, $true))
    }
}
$reader = New-Object Xml.XmlNodeReader($document)
try {
    $database = [Microsoft.AnalysisServices.Utils]::Deserialize($reader, (New-Object Microsoft.AnalysisServices.Database))
}
finally { $reader.Dispose() }
$errors = New-Object Microsoft.AnalysisServices.ValidationErrorCollection
if (-not $database.Validate($errors, $true, [Microsoft.AnalysisServices.ServerEdition]::Developer64)) {
    $errors | Format-List * | Out-String | Write-Output
    throw 'Saved SSAS project failed offline AMO validation.'
}

$cube = $database.Cubes['BikeStores Sales']
$schema = $database.DataSourceViews['BikeStoresDW'].Schema
if ($database.Dimensions.Count -ne 6 -or $cube.Dimensions.Count -ne 6) { throw 'Expected six database and cube dimensions.' }
if ($schema.Tables.Count -ne 7 -or $schema.Relations.Count -ne 6) { throw 'Expected seven star tables and six fact-dimension relationships.' }
foreach ($table in $schema.Tables) {
    if ($table.PrimaryKey.Count -lt 1) { throw "Table has no DSV primary key: $($table.TableName)" }
    if ($table.ExtendedProperties['DbSchemaName'] -ne 'dbo') { throw 'DSV table is not bound to the dbo schema.' }
}
if ($cube.MeasureGroups.Count -ne 2) { throw 'Expected Sales and Sales Orders measure groups.' }
foreach ($group in $cube.MeasureGroups) {
    if ($group.Partitions.Count -ne 1 -or $group.Dimensions.Count -ne 6) { throw "Incomplete measure group: $($group.ID)" }
    $binding = $group.Partitions[0].Source
    if ($binding.DataSourceID -ne 'BikeStoresDW' -or $binding.DbSchemaName -ne 'dbo' -or $binding.DbTableName -ne 'FactSales') { throw 'Partition source is not dbo.FactSales.' }
}
if ($cube.MeasureGroups['Sales Orders'].Measures['Orders'].AggregateFunction -ne 'DistinctCount') { throw 'Orders must use DistinctCount.' }
foreach ($name in @('Net Sales', 'Gross Sales', 'Discount Amount')) {
    if ($cube.MeasureGroups['Sales'].Measures[$name].DataType -ne 'Currency') { throw 'Monetary measures must preserve four-decimal precision.' }
}

# Inspect every persisted column reference against the persisted DSV, independently
# of AMO validation options. This also catches accidental table/column renaming.
$dbns.AddNamespace('xsi', 'http://www.w3.org/2001/XMLSchema-instance')
$bindings = $document.SelectNodes('//*[@xsi:type="ColumnBinding"]', $dbns)
foreach ($binding in $bindings) {
    if (-not $schema.Tables.Contains($binding.TableID)) { throw "Unknown source table: $($binding.TableID)" }
    if (-not $schema.Tables[$binding.TableID].Columns.Contains($binding.ColumnID)) { throw "Unknown source column: $($binding.TableID).$($binding.ColumnID)" }
}
Write-Output ('Saved files PASS: {0} dimensions, {1} measure groups, {2} partitions, {3} DSV relationships, {4} column bindings.' -f $database.Dimensions.Count, $cube.MeasureGroups.Count, 2, $schema.Relations.Count, $bindings.Count)
Write-Output 'Validation is offline; Visual Studio Build, Deploy and Process require the SSAS toolchain and server.'
