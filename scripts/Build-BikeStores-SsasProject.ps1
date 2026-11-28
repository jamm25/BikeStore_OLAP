<#
.SYNOPSIS
Rebuilds the checked-in SSAS Multidimensional designer project using Microsoft AMO.
.DESCRIPTION
Maintainer tool; opening the existing .sln does not require running this script.
Reads the column registry in 05_create_star_schema.sql, creates an offline AMO
model, validates it and serializes the Visual Studio project files. Does not
connect to SQL Server or deploy/process a cube. Requires Windows PowerShell 5.1
and Microsoft.AnalysisServices assemblies (for example, those installed by SSMS).
Regeneration overwrites designer files in OutputDirectory; save manual edits first.
#>
[CmdletBinding()]
param(
    [string]$AmoDirectory = 'C:\Program Files\Microsoft SQL Server Management Studio 22\Release\Common7\IDE',
    [string]$SqlServer = '.\SQLEXPRESS',
    [string]$AnalysisServer = 'localhost',
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'olap\BikeStoresOLAP')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repoRoot = Split-Path -Parent $PSScriptRoot
foreach ($assemblyName in @('Microsoft.AnalysisServices.Core.dll', 'Microsoft.AnalysisServices.dll')) {
    $assemblyPath = Join-Path $AmoDirectory $assemblyName
    if (-not (Test-Path -LiteralPath $assemblyPath)) { throw "AMO assembly not found: $assemblyPath" }
    [void][Reflection.Assembly]::LoadFrom($assemblyPath)
}
Add-Type -AssemblyName System.Data
$amoNamespace = 'http://schemas.microsoft.com/analysisservices/2003/engine'
$utf8 = New-Object Text.UTF8Encoding($false)
$xmlSettings = New-Object Xml.XmlWriterSettings
$xmlSettings.Indent = $true
$xmlSettings.Encoding = $utf8
$xmlSettings.NewLineChars = "`r`n"

function ConvertTo-AmoDocument {
    param([Microsoft.AnalysisServices.MajorObject]$Object)
    $builder = New-Object Text.StringBuilder
    $writer = [Xml.XmlWriter]::Create($builder, $xmlSettings)
    try { [Microsoft.AnalysisServices.Utils]::Serialize($writer, $Object, $false) }
    finally { $writer.Dispose() }
    return ,([xml]$builder.ToString())
}

function Save-XmlFile {
    param([xml]$Document, [string]$Name)
    $writer = [Xml.XmlWriter]::Create((Join-Path $OutputDirectory $Name), $xmlSettings)
    try { $Document.Save($writer) } finally { $writer.Dispose() }
}

$db = New-Object Microsoft.AnalysisServices.Database
$db.ID = 'BikeStoresOLAP'
$db.Name = 'BikeStoresOLAP'
$db.Description = 'BikeStores sales cube over a physical SQL Server star schema.'
$db.Language = 1033
$db.Collation = 'Latin1_General_100_CI_AS'
$db.CompatibilityLevel = 1100

$ds = New-Object Microsoft.AnalysisServices.RelationalDataSource
$ds.ID = 'BikeStoresDW'
$ds.Name = 'BikeStoresDW'
$connection = New-Object Data.OleDb.OleDbConnectionStringBuilder
$connection['Provider'] = 'MSOLEDBSQL'
$connection['Data Source'] = $SqlServer
$connection['Initial Catalog'] = 'BikeStoresDW'
$connection['Integrated Security'] = 'SSPI'
$connection['Use Encryption for Data'] = $true
$connection['Trust Server Certificate'] = $true
$ds.ConnectionString = $connection.ConnectionString
$ds.ImpersonationInfo = New-Object Microsoft.AnalysisServices.ImpersonationInfo
$ds.ImpersonationInfo.ImpersonationMode = [Microsoft.AnalysisServices.ImpersonationMode]::ImpersonateServiceAccount
[void]$db.DataSources.Add($ds)

# The SQL registry is the single source of column names, sizes, types and NULL rules.
$ddl = [IO.File]::ReadAllText((Join-Path $repoRoot 'database\05_create_star_schema.sql'))
$columnPattern = "\(N'(?<table>[^']+)',N'(?<column>[^']+)',N'(?<type>[^']+)',(?<size>\d+),(?<precision>\d+),(?<scale>\d+),(?<nullable>[01])\)"
$columnMatches = [regex]::Matches($ddl, $columnPattern)
if ($columnMatches.Count -ne 51) { throw "Unexpected warehouse column registry: $($columnMatches.Count) columns; expected 51." }
$schema = New-Object Data.DataSet('BikeStoresDW')
$schema.Locale = [Globalization.CultureInfo]::InvariantCulture
$oleTypes = @{}
foreach ($match in $columnMatches) {
    $tableName = $match.Groups['table'].Value
    $tableID = 'dbo_' + $tableName
    $columnName = $match.Groups['column'].Value
    $sqlType = $match.Groups['type'].Value
    $size = [int]$match.Groups['size'].Value
    if (-not $schema.Tables.Contains($tableID)) {
        $table = $schema.Tables.Add($tableID)
        $table.ExtendedProperties['DbSchemaName'] = 'dbo'
        $table.ExtendedProperties['DbTableName'] = $tableName
        $table.ExtendedProperties['TableType'] = 'Table'
        $table.ExtendedProperties['FriendlyName'] = $tableName
    }
    $table = $schema.Tables[$tableID]
    switch ($sqlType) {
        'int'      { $clrType = [int];      $oleType = [Data.OleDb.OleDbType]::Integer }
        'smallint' { $clrType = [int16];    $oleType = [Data.OleDb.OleDbType]::SmallInt }
        'tinyint'  { $clrType = [byte];     $oleType = [Data.OleDb.OleDbType]::UnsignedTinyInt }
        'date'     { $clrType = [datetime]; $oleType = [Data.OleDb.OleDbType]::Date }
        # SSAS Currency is a fixed 4-decimal integer, preserving source monetary precision.
        'decimal'  { $clrType = [decimal];  $oleType = [Data.OleDb.OleDbType]::Currency }
        'varchar'  { $clrType = [string];   $oleType = [Data.OleDb.OleDbType]::WChar }
        'nvarchar' { $clrType = [string];   $oleType = [Data.OleDb.OleDbType]::WChar; $size = $size / 2 }
        default { throw "Unsupported SQL type in registry: $sqlType" }
    }
    $column = $table.Columns.Add($columnName, $clrType)
    $column.AllowDBNull = ($match.Groups['nullable'].Value -eq '1')
    $column.ExtendedProperties['DbColumnName'] = $columnName
    $column.ExtendedProperties['FriendlyName'] = $columnName
    $column.ExtendedProperties['DataSize'] = $size
    if ($clrType -eq [string]) { $column.MaxLength = $size }
    $oleTypes[$tableID + '.' + $columnName] = $oleType
}

$dimensionSpecs = @(
    @('Date',         'DimDate',        'Date',     'DateKey',        'OrderDateKey'),
    @('Product',      'DimProduct',     'Product',  'ProductKey',     'ProductKey'),
    @('Store',        'DimStore',       'Store',    'StoreKey',       'StoreKey'),
    @('Staff',        'DimStaff',       'Staff',    'StaffKey',       'StaffKey'),
    @('Customer',     'DimCustomer',    'Customer', 'CustomerKey',    'CustomerKey'),
    @('Order Status', 'DimOrderStatus', 'Status',   'OrderStatusKey', 'OrderStatusKey')
)
foreach ($spec in $dimensionSpecs) {
    $table = $schema.Tables['dbo_' + $spec[1]]
    $table.PrimaryKey = [Data.DataColumn[]]@($table.Columns[$spec[3]])
    [void]$schema.Relations.Add(('FK_FactSales_' + $spec[1]), $table.Columns[$spec[3]], $schema.Tables['dbo_FactSales'].Columns[$spec[4]], $true)
}
$schema.Tables['dbo_FactSales'].PrimaryKey = [Data.DataColumn[]]@($schema.Tables['dbo_FactSales'].Columns['OrderID'], $schema.Tables['dbo_FactSales'].Columns['ItemID'])
$dsv = New-Object Microsoft.AnalysisServices.DataSourceView
$dsv.ID = 'BikeStoresDW'
$dsv.Name = 'BikeStoresDW Star Schema'
$dsv.DataSourceID = $ds.ID
$dsv.Schema = $schema
[void]$db.DataSourceViews.Add($dsv)

function New-DataItem {
    param([string]$Table, [string]$Column)
    $tableID = 'dbo_' + $Table
    $dataColumn = $schema.Tables[$tableID].Columns[$Column]
    if ($null -eq $dataColumn) { throw "Unknown source column $tableID.$Column" }
    $item = New-Object Microsoft.AnalysisServices.DataItem($tableID, $Column, $oleTypes[$tableID + '.' + $Column])
    if ($dataColumn.DataType -eq [string]) { $item.DataSize = $dataColumn.MaxLength }
    $item.NullProcessing = [Microsoft.AnalysisServices.NullProcessing]::Error
    return $item
}

function Add-Attribute {
    param([Microsoft.AnalysisServices.Dimension]$Dimension, [string]$Table, [string]$Name,
          [string]$KeyColumn, [string]$NameColumn, [switch]$Key)
    $attribute = $Dimension.Attributes.Add($Name)
    [void]$attribute.KeyColumns.Add((New-DataItem $Table $KeyColumn))
    if ($NameColumn) {
        $attribute.NameColumn = New-DataItem $Table $NameColumn
        # Captions must be strings, including captions derived from year/date keys.
        $attribute.NameColumn.DataType = [Data.OleDb.OleDbType]::WChar
        if ($attribute.NameColumn.DataSize -le 0) { $attribute.NameColumn.DataSize = 40 }
    }
    $attribute.OrderBy = [Microsoft.AnalysisServices.OrderBy]::Key
    if ($Key) { $attribute.Usage = [Microsoft.AnalysisServices.AttributeUsage]::Key }
    return $attribute
}

function Add-Relationship {
    param([Microsoft.AnalysisServices.Dimension]$Dimension, [string]$From, [string]$To)
    [void]$Dimension.Attributes[$From].AttributeRelationships.Add($To)
}

function Add-Hierarchy {
    param([Microsoft.AnalysisServices.Dimension]$Dimension, [string]$Name, [string[]]$Levels)
    $hierarchy = $Dimension.Hierarchies.Add($Name)
    foreach ($levelName in $Levels) { $hierarchy.Levels.Add($levelName).SourceAttributeID = $levelName }
}

foreach ($spec in $dimensionSpecs) {
    $dimension = $db.Dimensions.Add($spec[0])
    $dimension.Source = New-Object Microsoft.AnalysisServices.DataSourceViewBinding($dsv.ID)
    $dimension.StorageMode = [Microsoft.AnalysisServices.DimensionStorageMode]::Molap
    $dimension.UnknownMember = [Microsoft.AnalysisServices.UnknownMemberBehavior]::None
    $dimension.AttributeAllMemberName = 'All ' + $spec[0]
    switch ($spec[0]) {
        'Date' {
            $dimension.Type = [Microsoft.AnalysisServices.DimensionType]::Time
            $attr = Add-Attribute $dimension 'DimDate' 'Date' 'DateKey' 'FullDate' -Key
            $attr.Type = [Microsoft.AnalysisServices.AttributeType]::Days
            $attr = Add-Attribute $dimension 'DimDate' 'Year' 'CalendarYear' 'CalendarYear'
            $attr.Type = [Microsoft.AnalysisServices.AttributeType]::Years
            $attr = Add-Attribute $dimension 'DimDate' 'Quarter' 'YearQuarterKey' 'YearQuarterLabel'
            $attr.Type = [Microsoft.AnalysisServices.AttributeType]::Quarters
            $attr = Add-Attribute $dimension 'DimDate' 'Month' 'YearMonthKey' 'YearMonthLabel'
            $attr.Type = [Microsoft.AnalysisServices.AttributeType]::Months
            Add-Relationship $dimension 'Date' 'Month'
            Add-Relationship $dimension 'Month' 'Quarter'
            Add-Relationship $dimension 'Quarter' 'Year'
            Add-Hierarchy $dimension 'Calendar' @('Year', 'Quarter', 'Month', 'Date')
        }
        'Product' {
            $dimension.Type = [Microsoft.AnalysisServices.DimensionType]::Products
            $attr = Add-Attribute $dimension 'DimProduct' 'Product' 'ProductKey' 'ProductName' -Key
            $attr = Add-Attribute $dimension 'DimProduct' 'Category' 'CategoryKey' 'CategoryName'
            $attr = Add-Attribute $dimension 'DimProduct' 'Brand' 'BrandKey' 'BrandName'
            $attr = Add-Attribute $dimension 'DimProduct' 'Model Year' 'ModelYear' 'ModelYear'
            Add-Relationship $dimension 'Product' 'Category'
            Add-Relationship $dimension 'Product' 'Brand'
            Add-Relationship $dimension 'Product' 'Model Year'
            Add-Hierarchy $dimension 'By Category' @('Category', 'Product')
            Add-Hierarchy $dimension 'By Brand' @('Brand', 'Product')
        }
        'Store' {
            $attr = Add-Attribute $dimension 'DimStore' 'Store' 'StoreKey' 'StoreName' -Key
            $attr = Add-Attribute $dimension 'DimStore' 'State' 'StoreState' 'StoreState'
            $attr = Add-Attribute $dimension 'DimStore' 'City' 'StoreCityKey' 'StoreCity'
            Add-Relationship $dimension 'Store' 'City'
            Add-Relationship $dimension 'City' 'State'
            Add-Hierarchy $dimension 'Geography' @('State', 'City', 'Store')
        }
        'Staff' {
            $attr = Add-Attribute $dimension 'DimStaff' 'Staff' 'StaffKey' 'StaffName' -Key
            $attr = Add-Attribute $dimension 'DimStaff' 'Active' 'IsActive' 'IsActive'
            Add-Relationship $dimension 'Staff' 'Active'
        }
        'Customer' {
            $attr = Add-Attribute $dimension 'DimCustomer' 'Customer' 'CustomerKey' 'CustomerName' -Key
            $attr = Add-Attribute $dimension 'DimCustomer' 'State' 'CustomerState' 'CustomerState'
            $attr = Add-Attribute $dimension 'DimCustomer' 'City' 'CustomerCityKey' 'CustomerCity'
            Add-Relationship $dimension 'Customer' 'City'
            Add-Relationship $dimension 'City' 'State'
            Add-Hierarchy $dimension 'Geography' @('State', 'City', 'Customer')
        }
        'Order Status' {
            $attr = Add-Attribute $dimension 'DimOrderStatus' 'Status' 'OrderStatusKey' 'StatusName' -Key
        }
    }
}

$cube = $db.Cubes.Add('BikeStores Sales')
$cube.Description = 'Sales by date, product, store, staff, customer and order status.'
$cube.Source = New-Object Microsoft.AnalysisServices.DataSourceViewBinding($dsv.ID)
$cube.StorageMode = [Microsoft.AnalysisServices.StorageMode]::Molap
$cube.DefaultMeasure = '[Measures].[Completed Net Sales]'
foreach ($spec in $dimensionSpecs) { [void]$cube.Dimensions.Add($spec[0]) }

function Add-Measure {
    param([Microsoft.AnalysisServices.MeasureGroup]$Group, [string]$Name, [string]$Column,
          [Microsoft.AnalysisServices.AggregationFunction]$Aggregate, [string]$Format,
          [Microsoft.AnalysisServices.MeasureDataType]$Type)
    $measure = $Group.Measures.Add($Name)
    $measure.Source = New-DataItem 'FactSales' $Column
    $measure.Source.NullProcessing = [Microsoft.AnalysisServices.NullProcessing]::Automatic
    $measure.AggregateFunction = $Aggregate
    $measure.DataType = $Type
    $measure.FormatString = $Format
    $measure.DisplayFolder = 'All statuses'
}

$sales = $cube.MeasureGroups.Add('Sales')
$sales.Type = [Microsoft.AnalysisServices.MeasureGroupType]::Sales
$sales.StorageMode = [Microsoft.AnalysisServices.StorageMode]::Molap
Add-Measure $sales 'Net Sales' 'NetAmount' Sum '#,##0.00' Currency
Add-Measure $sales 'Gross Sales' 'GrossAmount' Sum '#,##0.00' Currency
Add-Measure $sales 'Discount Amount' 'DiscountAmount' Sum '#,##0.00' Currency
Add-Measure $sales 'Units' 'Quantity' Sum '#,##0' BigInt
Add-Measure $sales 'Sales Lines' 'ItemID' Count '#,##0' BigInt
$orders = $cube.MeasureGroups.Add('Sales Orders')
$orders.StorageMode = [Microsoft.AnalysisServices.StorageMode]::Molap
Add-Measure $orders 'Orders' 'OrderID' DistinctCount '#,##0' BigInt

foreach ($group in @($sales, $orders)) {
    foreach ($spec in $dimensionSpecs) {
        $usage = New-Object Microsoft.AnalysisServices.RegularMeasureGroupDimension($spec[0])
        [void]$group.Dimensions.Add($usage)
        $granularity = $usage.Attributes.Add($spec[2])
        $granularity.Type = [Microsoft.AnalysisServices.MeasureGroupAttributeType]::Granularity
        [void]$granularity.KeyColumns.Add((New-DataItem 'FactSales' $spec[4]))
    }
    $partition = $group.Partitions.Add($group.ID + ' All')
    $partition.Source = New-Object Microsoft.AnalysisServices.TableBinding($ds.ID, 'dbo', 'FactSales')
    $partition.StorageMode = [Microsoft.AnalysisServices.StorageMode]::Molap
}

$mdx = @'
CALCULATE;
CREATE MEMBER CURRENTCUBE.[Measures].[Completed Net Sales]
 AS ([Measures].[Net Sales], [Order Status].[Status].&[4]),
 FORMAT_STRING = '#,##0.00', VISIBLE = 1, DISPLAY_FOLDER = 'Completed orders';
CREATE MEMBER CURRENTCUBE.[Measures].[Completed Units]
 AS ([Measures].[Units], [Order Status].[Status].&[4]),
 FORMAT_STRING = '#,##0', VISIBLE = 1, DISPLAY_FOLDER = 'Completed orders';
CREATE MEMBER CURRENTCUBE.[Measures].[Completed Orders]
 AS ([Measures].[Orders], [Order Status].[Status].&[4]),
 FORMAT_STRING = '#,##0', VISIBLE = 1, DISPLAY_FOLDER = 'Completed orders';
CREATE MEMBER CURRENTCUBE.[Measures].[Average Order Value]
 AS IIF(IsEmpty([Measures].[Completed Orders]) OR [Measures].[Completed Orders] = 0,
        NULL, [Measures].[Completed Net Sales] / [Measures].[Completed Orders]),
 FORMAT_STRING = '#,##0.00', VISIBLE = 1, DISPLAY_FOLDER = 'Completed orders';
CREATE MEMBER CURRENTCUBE.[Measures].[Weighted Discount Rate]
 AS IIF(IsEmpty(([Measures].[Gross Sales], [Order Status].[Status].&[4]))
        OR ([Measures].[Gross Sales], [Order Status].[Status].&[4]) = 0,
        NULL, ([Measures].[Discount Amount], [Order Status].[Status].&[4])
              / ([Measures].[Gross Sales], [Order Status].[Status].&[4])),
 FORMAT_STRING = '0.00%', VISIBLE = 1, DISPLAY_FOLDER = 'Completed orders';
'@
$script = $cube.MdxScripts.Add('MdxScript')
$script.DefaultScript = $true
[void]$script.Commands.Add((New-Object Microsoft.AnalysisServices.Command($mdx)))

# Offline AMO validation catches broken references, dimension grain and bindings.
$validation = New-Object Microsoft.AnalysisServices.ValidationErrorCollection
if (-not $db.Validate($validation, $true, [Microsoft.AnalysisServices.ServerEdition]::Developer64)) {
    $validation | Format-List * | Out-String | Write-Output
    throw 'Offline AMO model validation failed.'
}

[void][IO.Directory]::CreateDirectory($OutputDirectory)
Save-XmlFile (ConvertTo-AmoDocument $ds) 'BikeStoresDW.ds'
Save-XmlFile (ConvertTo-AmoDocument $dsv) 'BikeStoresDW.dsv'
foreach ($dimension in $db.Dimensions) { Save-XmlFile (ConvertTo-AmoDocument $dimension) ($dimension.ID + '.dim') }

# Visual Studio keeps partition definitions in a dependent file with a Cube root.
$cubeDocument = ConvertTo-AmoDocument $cube
$partitionDocument = New-Object Xml.XmlDocument
$partitionRoot = $partitionDocument.CreateElement('Cube', $amoNamespace)
[void]$partitionDocument.AppendChild($partitionRoot)
$idNode = $partitionDocument.CreateElement('ID', $amoNamespace)
$idNode.InnerText = $cube.ID
[void]$partitionRoot.AppendChild($idNode)
$partitionGroups = $partitionDocument.CreateElement('MeasureGroups', $amoNamespace)
[void]$partitionRoot.AppendChild($partitionGroups)
$ns = New-Object Xml.XmlNamespaceManager($cubeDocument.NameTable)
$ns.AddNamespace('a', $amoNamespace)
foreach ($groupNode in $cubeDocument.SelectNodes('/a:Cube/a:MeasureGroups/a:MeasureGroup', $ns)) {
    $partitionGroup = $partitionDocument.CreateElement('MeasureGroup', $amoNamespace)
    [void]$partitionGroup.AppendChild($partitionDocument.ImportNode($groupNode.SelectSingleNode('a:ID', $ns), $true))
    $partitions = $groupNode.SelectSingleNode('a:Partitions', $ns)
    [void]$partitionGroup.AppendChild($partitionDocument.ImportNode($partitions, $true))
    [void]$partitionGroups.AppendChild($partitionGroup)
    [void]$groupNode.RemoveChild($partitions)
}
Save-XmlFile $cubeDocument 'BikeStores Sales.cube'
Save-XmlFile $partitionDocument 'BikeStores Sales.partitions'

$databaseDocument = ConvertTo-AmoDocument $db
$dbns = New-Object Xml.XmlNamespaceManager($databaseDocument.NameTable)
$dbns.AddNamespace('a', $amoNamespace)
foreach ($collectionName in @('Dimensions', 'Cubes', 'DataSources', 'DataSourceViews')) {
    $node = $databaseDocument.SelectSingleNode('/a:Database/a:' + $collectionName, $dbns)
    if ($null -ne $node) { $node.RemoveAll() }
}
Save-XmlFile $databaseDocument 'BikeStoresOLAP.database'

$dimensionItems = ($dimensionSpecs | ForEach-Object {
    '    <ProjectItem><Name>' + $_[0] + '.dim</Name><FullPath>' + $_[0] + '.dim</FullPath></ProjectItem>'
}) -join "`r`n"
$escapedConnection = [Security.SecurityElement]::Escape($ds.ConnectionString)
$escapedServer = [Security.SecurityElement]::Escape($AnalysisServer)
$project = @"
<Project xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <ProductVersion>16.0.0.0</ProductVersion>
  <SchemaVersion>9.0.2.10</SchemaVersion>
  <Database><Name>BikeStoresOLAP.database</Name><FullPath>BikeStoresOLAP.database</FullPath></Database>
  <Cubes>
    <ProjectItem><Name>BikeStores Sales.cube</Name><FullPath>BikeStores Sales.cube</FullPath>
      <Dependencies><ProjectItem><Name>BikeStores Sales.partitions</Name><FullPath>BikeStores Sales.partitions</FullPath></ProjectItem></Dependencies>
    </ProjectItem>
  </Cubes>
  <Dimensions>
$dimensionItems
  </Dimensions>
  <DataSources><ProjectItem><Name>BikeStoresDW.ds</Name><FullPath>BikeStoresDW.ds</FullPath></ProjectItem></DataSources>
  <DataSourceViews><ProjectItem><Name>BikeStoresDW.dsv</Name><FullPath>BikeStoresDW.dsv</FullPath></ProjectItem></DataSourceViews>
  <Configurations><Configuration><Name>Development</Name><Options>
    <OutputPath>bin\</OutputPath>
    <ConnectionMappings><ConfigurationSetting><Id>BikeStoresDW</Id><Name>BikeStoresDW</Name><Value xsi:type="xsd:string">$escapedConnection</Value></ConfigurationSetting></ConnectionMappings>
    <ConnectionSecurityMappings><ConfigurationSetting><Id>BikeStoresDW</Id><Name>BikeStoresDW</Name><Value xsi:type="xsd:int">0</Value></ConfigurationSetting></ConnectionSecurityMappings>
  </Options></Configuration></Configurations>
</Project>
"@
Save-XmlFile ([xml]$project) 'BikeStoresOLAP.dwproj'
# Per-user deployment endpoints follow Microsoft's sample .dwproj.user format.
# This local settings file is ignored by Git; set build edition/version in VS.
$userSettings = @"
<AnalysisServicesUserConfiguration xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <Configurations><Configuration><Name>Development</Name><Options>
    <TargetServer>$escapedServer</TargetServer>
    <TargetDatabase>BikeStoresOLAP</TargetDatabase>
    <StartObject><ObjectId></ObjectId><ObjectType>Current</ObjectType></StartObject>
  </Options></Configuration></Configurations>
</AnalysisServicesUserConfiguration>
"@
Save-XmlFile ([xml]$userSettings) 'BikeStoresOLAP.dwproj.user'
$solution = @'
Microsoft Visual Studio Solution File, Format Version 12.00
# Visual Studio Version 17
VisualStudioVersion = 17.0.31903.59
MinimumVisualStudioVersion = 10.0.40219.1
Project("{D2ABAB84-BF74-430A-B69E-9DC6D40DDA17}") = "BikeStoresOLAP", "__SSAS_PROJECT_DIRECTORY__\BikeStoresOLAP.dwproj", "{1D758CB0-6987-44B9-87CE-77C994E43C3D}"
EndProject
Global
	GlobalSection(SolutionConfigurationPlatforms) = preSolution
		Development|Default = Development|Default
	EndGlobalSection
	GlobalSection(ProjectConfigurationPlatforms) = postSolution
		{1D758CB0-6987-44B9-87CE-77C994E43C3D}.Development|Default.ActiveCfg = Development
		{1D758CB0-6987-44B9-87CE-77C994E43C3D}.Development|Default.Build.0 = Development
		{1D758CB0-6987-44B9-87CE-77C994E43C3D}.Development|Default.Deploy.0 = Development
	EndGlobalSection
	GlobalSection(SolutionProperties) = preSolution
		HideSolutionNode = FALSE
	EndGlobalSection
EndGlobal
'@
$projectFolderName = Split-Path -Leaf $OutputDirectory.TrimEnd('\', '/')
$solution = $solution.Replace('__SSAS_PROJECT_DIRECTORY__', $projectFolderName)
$solution = $solution.Replace("`r`n", "`n").Replace("`n", "`r`n")
[IO.File]::WriteAllText((Join-Path (Split-Path -Parent $OutputDirectory) 'BikeStoresOLAP.sln'), $solution + "`r`n", $utf8)
& (Join-Path $PSScriptRoot 'Test-BikeStores-SsasProject.ps1') -AmoDirectory $AmoDirectory -ProjectDirectory $OutputDirectory
Write-Output ('Generated and offline-validated: {0} dimensions, {1} measure groups, {2} source relationships.' -f $db.Dimensions.Count, $cube.MeasureGroups.Count, $schema.Relations.Count)
Write-Output 'Open olap\BikeStoresOLAP.sln in Visual Studio with the Analysis Services Projects extension.'
Write-Output 'Deployment and processing still require a configured SSAS Multidimensional server.'
