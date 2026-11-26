<#
.SYNOPSIS
Creates or safely reuses the BikeStores sample database, deploys OLAP views,
validates known totals and exports the prepared OLAP query results to CSV.
.DESCRIPTION
Run from the same Windows PowerShell session that successfully ran
Test-SqlConnection.ps1. This script never drops a database, deletes rows,
or overwrites an unrecognized/partial database. It creates BikeStores only
when no database with that name is visible, and initializes it only if empty.
If any setup step fails, it rolls back that transaction and leaves the newly
created database in place; it does not attempt a DROP DATABASE cleanup.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$createFile = Join-Path $root 'database\01_create_objects.sql'
$loadFile = Join-Path $root 'database\02_load_sample_data.sql'
$viewsFile = Join-Path $root 'database\03_olap_views.sql'
$queriesFile = Join-Path $root 'database\04_olap_queries.sql'
$databaseName = 'BikeStores'

foreach ($file in @($createFile, $loadFile, $viewsFile, $queriesFile)) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Required file not found: $file"
    }
}

Add-Type -AssemblyName System.Data
$builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$builder['Data Source'] = 'lpc:.\SQLEXPRESS'
$builder['Initial Catalog'] = 'master'
$builder['Integrated Security'] = $true
$builder['Encrypt'] = $true
$builder['TrustServerCertificate'] = $true
$builder['Connect Timeout'] = 10
$builder['Pooling'] = $false
$builder['Application Name'] = 'BikeStoresOlapSetup'
$connection = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString

function Invoke-SqlNonQuery {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [AllowNull()][System.Data.SqlClient.SqlTransaction]$Transaction,
        [string]$Text,
        [int]$TimeoutSeconds = 0
    )
    $command = $Connection.CreateCommand()
    try {
        $command.CommandTimeout = $TimeoutSeconds
        $command.CommandText = $Text
        if ($null -ne $Transaction) { $command.Transaction = $Transaction }
        [void]$command.ExecuteNonQuery()
    }
    finally { $command.Dispose() }
}

function Invoke-SqlScalar {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [string]$Text
    )
    $command = $Connection.CreateCommand()
    try {
        $command.CommandTimeout = 30
        $command.CommandText = $Text
        return $command.ExecuteScalar()
    }
    finally { $command.Dispose() }
}

function Invoke-SqlBatches {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [System.Data.SqlClient.SqlTransaction]$Transaction,
        [string]$Text,
        [string]$Description
    )
    $batches = [regex]::Split($Text, '(?im)^\s*GO\s*(?:--[^\r\n]*)?\s*$')
    $number = 0
    foreach ($batch in $batches) {
        if ([string]::IsNullOrWhiteSpace($batch)) { continue }
        $number++
        Invoke-SqlNonQuery -Connection $Connection -Transaction $Transaction `
            -Text $batch -TimeoutSeconds 0
        if (($number % 100) -eq 0) {
            Write-Output ("  {0}: completed {1} SQL batch(es)." -f $Description, $number)
        }
    }
    Write-Output ("  {0}: completed {1} SQL batch(es)." -f $Description, $number)
}

function Invoke-ReadQueryExport {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [string]$Text,
        [string]$OutputDirectory
    )
    $batches = [regex]::Split($Text, '(?im)^\s*GO\s*(?:--[^\r\n]*)?\s*$')
    $resultNumber = 0
    foreach ($batch in $batches) {
        if ([string]::IsNullOrWhiteSpace($batch)) { continue }
        $command = $Connection.CreateCommand()
        $dataSet = New-Object System.Data.DataSet
        try {
            $command.CommandTimeout = 120
            $command.CommandText = $batch
            $adapter = New-Object System.Data.SqlClient.SqlDataAdapter $command
            try { [void]$adapter.Fill($dataSet) }
            finally { $adapter.Dispose() }

            foreach ($table in $dataSet.Tables) {
                if ($table.Columns.Count -eq 0) { continue }
                $resultNumber++
                $csvPath = Join-Path $OutputDirectory ('olap_result_{0:d2}.csv' -f $resultNumber)
                $rows = New-Object 'System.Collections.Generic.List[object]'
                foreach ($dataRow in $table.Rows) {
                    $properties = [ordered]@{}
                    foreach ($column in $table.Columns) {
                        $value = $dataRow[$column]
                        if ($value -is [System.DBNull]) { $value = $null }
                        $properties[$column.ColumnName] = $value
                    }
                    $rows.Add([pscustomobject]$properties)
                }
                if ($rows.Count -gt 0) {
                    $rows.ToArray() | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
                }
                else {
                    $header = ($table.Columns | ForEach-Object {
                        '"' + ([string]$_.ColumnName).Replace('"', '""') + '"'
                    }) -join ','
                    Set-Content -LiteralPath $csvPath -Value $header -Encoding UTF8
                }
                Write-Output ("  Saved result {0}: {1} row(s), {2}." -f $resultNumber, $table.Rows.Count, $csvPath)
            }
        }
        finally {
            $dataSet.Dispose()
            $command.Dispose()
        }
    }
    if ($resultNumber -ne 17) {
        throw "Expected 17 OLAP result sets, received $resultNumber. No database rows were changed by the queries."
    }
}

try {
    Write-Output 'Connecting to local SQLEXPRESS using Windows Authentication...'
    $connection.Open()

    $exists = [int](Invoke-SqlScalar -Connection $connection -Text `
        "SELECT COUNT(*) FROM sys.databases WHERE name = N'BikeStores';")
    if ($exists -eq 0) {
        Write-Output 'BikeStores is not visible in sys.databases. Requesting creation of a new BikeStores database...'
        Invoke-SqlNonQuery -Connection $connection -Transaction $null `
            -Text 'CREATE DATABASE [BikeStores];' -TimeoutSeconds 60
        $createdHere = $true
        Write-Output 'Created a new empty BikeStores database.'
    }
    else {
        $createdHere = $false
        Write-Output 'BikeStores already exists. Checking whether it is a clean sample database...'
    }

    $connection.ChangeDatabase($databaseName)
    if ($createdHere) {
        $transaction = $connection.BeginTransaction()
        try {
            Invoke-SqlNonQuery -Connection $connection -Transaction $transaction `
                -Text 'SET XACT_ABORT ON;' -TimeoutSeconds 30
            $createText = [System.IO.File]::ReadAllText($createFile)
            Invoke-SqlBatches -Connection $connection -Transaction $transaction `
                -Text $createText -Description 'Create schemas and tables'

            $loadText = [System.IO.File]::ReadAllText($loadFile)
            # ChangeDatabase already selected the target; avoid USE during a transaction.
            $loadText = [regex]::Replace($loadText,
                '(?im)^\s*USE\s+\[?BikeStores\]?\s*;?\s*$', '')
            Write-Output '  Loading the supplied sample rows (this may take a few minutes)...'
            Invoke-SqlNonQuery -Connection $connection -Transaction $transaction `
                -Text $loadText -TimeoutSeconds 0
            $transaction.Commit()
            Write-Output 'Database structure and sample data committed.'
        }
        catch {
            try { $transaction.Rollback() } catch { }
            throw "Sample database initialization failed and its transaction was rolled back. The empty BikeStores database was left in place. Details: $($_.Exception.Message)"
        }
        finally { $transaction.Dispose() }
    }

    $countCommand = $connection.CreateCommand()
    $countCommand.CommandTimeout = 30
    $countCommand.CommandText = @'
SELECT e.SchemaName, e.TableName, e.ExpectedCount,
       COALESCE(SUM(CONVERT(bigint, ps.row_count)), CONVERT(bigint, -1)) AS ActualCount
FROM (VALUES
  (N'production', N'brands', 9), (N'production', N'categories', 7),
  (N'production', N'products', 321), (N'sales', N'customers', 1445),
  (N'sales', N'stores', 3), (N'sales', N'staffs', 10),
  (N'sales', N'orders', 1615), (N'sales', N'order_items', 4722),
  (N'production', N'stocks', 939)
) AS e(SchemaName, TableName, ExpectedCount)
LEFT JOIN sys.schemas AS s ON s.name = e.SchemaName
LEFT JOIN sys.tables AS t ON t.schema_id = s.schema_id AND t.name = e.TableName
LEFT JOIN sys.dm_db_partition_stats AS ps
  ON ps.object_id = t.object_id AND ps.index_id IN (0,1)
GROUP BY e.SchemaName, e.TableName, e.ExpectedCount
ORDER BY e.SchemaName, e.TableName;
'@
    try {
        $countReader = $countCommand.ExecuteReader()
        $countRows = New-Object 'System.Collections.Generic.List[object]'
        try {
            while ($countReader.Read()) {
                $countRows.Add([pscustomobject]@{
                    Table = ([string]$countReader['SchemaName']) + '.' + ([string]$countReader['TableName'])
                    Expected = [long]$countReader['ExpectedCount']
                    Actual = [long]$countReader['ActualCount']
                })
            }
        }
        finally { $countReader.Dispose() }
    }
    finally { $countCommand.Dispose() }
    $countErrors = @($countRows | Where-Object { $_.Actual -ne $_.Expected })
    if ($countRows.Count -ne 9 -or $countErrors.Count -ne 0) {
        $details = ($countRows | ForEach-Object { '{0}={1} (expected {2})' -f $_.Table, $_.Actual, $_.Expected }) -join '; '
        throw "BikeStores exists but does not match the pristine BikeStores sample. I stopped without changing its data. Observed counts: $details"
    }
    Write-Output 'Verified all 9 sample table row counts.'

    $expectedViewNames = @('DimDate','DimProduct','DimStore','DimStaff','DimCustomer',
        'DimOrderStatus','FactSales','FactOrders','FactInventory')
    $analyticsSchema = [int](Invoke-SqlScalar -Connection $connection -Text `
        "SELECT CASE WHEN SCHEMA_ID(N'analytics') IS NULL THEN 0 ELSE 1 END;")
    if ($analyticsSchema -eq 0) {
        $viewTransaction = $connection.BeginTransaction()
        try {
            Invoke-SqlNonQuery -Connection $connection -Transaction $viewTransaction `
                -Text 'SET XACT_ABORT ON;' -TimeoutSeconds 30
            $viewsText = [System.IO.File]::ReadAllText($viewsFile)
            Invoke-SqlBatches -Connection $connection -Transaction $viewTransaction `
                -Text $viewsText -Description 'Create OLAP dimensions and facts'
            $viewTransaction.Commit()
        }
        catch {
            try { $viewTransaction.Rollback() } catch { }
            throw "OLAP view deployment failed and was rolled back. Details: $($_.Exception.Message)"
        }
        finally { $viewTransaction.Dispose() }
    }
    else {
        $viewNamesLiteral = ($expectedViewNames | ForEach-Object { "N'$_'" }) -join ','
        $existingViews = [int](Invoke-SqlScalar -Connection $connection -Text `
            "SELECT COUNT(*) FROM sys.views WHERE schema_id = SCHEMA_ID(N'analytics') AND name IN ($viewNamesLiteral);")
        if ($existingViews -ne $expectedViewNames.Count) {
            throw 'The analytics schema exists but does not contain all 9 expected views. I stopped without overwriting existing analytics objects.'
        }
        Write-Output 'Verified all 9 analytics views already exist; preserving them.'
    }

    $verify = $connection.CreateCommand()
    try {
        $verify.CommandTimeout = 30
        $verify.CommandText = @'
SELECT (SELECT COUNT(*) FROM analytics.FactOrders) AS order_count,
       (SELECT COUNT(*) FROM analytics.FactSales) AS order_item_count,
       (SELECT SUM(Quantity) FROM analytics.FactSales WHERE OrderStatusKey=4) AS completed_units,
       CAST((SELECT SUM(NetAmount) FROM analytics.FactSales WHERE OrderStatusKey=4) AS decimal(19,4)) AS completed_net_sales;
'@
        $reader = $verify.ExecuteReader()
        try {
            if (-not $reader.Read()) { throw 'The OLAP verification returned no row.' }
            $orderCount = [long]$reader['order_count']
            $itemCount = [long]$reader['order_item_count']
            $completedUnits = [long]$reader['completed_units']
            $completedNet = [decimal]$reader['completed_net_sales']
            $expectedNet = [decimal]::Parse('6662615.2441', [Globalization.CultureInfo]::InvariantCulture)
            if ($orderCount -ne 1615 -or $itemCount -ne 4722 -or
                $completedUnits -ne 6318 -or $completedNet -ne $expectedNet) {
                throw "OLAP totals do not match the source-file check. Actual: orders=$orderCount; lines=$itemCount; completed_units=$completedUnits; completed_net_sales=$completedNet."
            }
            [pscustomobject]@{
                Orders = $orderCount
                OrderItems = $itemCount
                CompletedUnits = $completedUnits
                CompletedNetSales = $completedNet
            } | Format-List
        }
        finally { $reader.Dispose() }
    }
    finally { $verify.Dispose() }

    $runId = Get-Date -Format 'yyyyMMdd_HHmmss'
    $resultsRoot = Join-Path $root 'results'
    New-Item -ItemType Directory -Force -Path $resultsRoot | Out-Null
    $outputDirectory = Join-Path $resultsRoot ("results_" + $runId)
    New-Item -ItemType Directory -Path $outputDirectory | Out-Null
    Write-Output "Exporting the prepared OLAP queries to $outputDirectory ..."
    $queriesText = [System.IO.File]::ReadAllText($queriesFile)
    Invoke-ReadQueryExport -Connection $connection -Text $queriesText -OutputDirectory $outputDirectory
    Write-Output ''
    Write-Output 'Done. The BikeStores database and OLAP views are ready; query results are saved as CSV.'
    Write-Output ("Results folder: {0}" -f $outputDirectory)
}
catch {
    Write-Output ''
    Write-Output ('Setup stopped: ' + $_.Exception.Message)
    Write-Output 'The script does not drop the database or delete user data.'
    exit 1
}
finally {
    if ($null -ne $connection) {
        if ($connection.State -ne [System.Data.ConnectionState]::Closed) { $connection.Close() }
        $connection.Dispose()
    }
}
