<#
.SYNOPSIS
Refreshes the standalone BikeStores dashboard from the local SQL Server database.
.DESCRIPTION
Read-only SQL queries against the existing analytics views. Creates a fresh
standalone HTML snapshot next to this script and opens it in the default browser.
No database rows or SQL Server settings are changed.
.EXAMPLE
& ".\scripts\Refresh-BikeStores-Dashboard.ps1"
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$templatePath = Join-Path $root 'dashboard\dashboard.template.html'
$outputPath = Join-Path $root 'dashboard\index.html'
if (-not (Test-Path -LiteralPath $templatePath -PathType Leaf)) {
    throw "Dashboard template not found: $templatePath"
}

Add-Type -AssemblyName System.Data
$builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$builder['Data Source'] = 'lpc:.\SQLEXPRESS'
$builder['Initial Catalog'] = 'BikeStores'
$builder['Integrated Security'] = $true
$builder['Encrypt'] = $true
$builder['TrustServerCertificate'] = $true
$builder['Connect Timeout'] = 10
$builder['Pooling'] = $false
$builder['Application Name'] = 'BikeStoresDashboardReadOnly'
$connection = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString

function Get-QueryRows {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [string]$Query
    )
    $command = $Connection.CreateCommand()
    try {
        $command.CommandTimeout = 60
        $command.CommandText = $Query
        $reader = $command.ExecuteReader()
        $rows = New-Object 'System.Collections.Generic.List[object]'
        try {
            while ($reader.Read()) {
                $values = [ordered]@{}
                for ($i = 0; $i -lt $reader.FieldCount; $i++) {
                    $value = $reader.GetValue($i)
                    if ($value -is [System.DBNull]) { $value = $null }
                    $values[$reader.GetName($i)] = $value
                }
                $rows.Add([pscustomobject]$values)
            }
        }
        finally { $reader.Dispose() }
        return ,$rows.ToArray()
    }
    finally { $command.Dispose() }
}

$salesQuery = @'
SELECT f.OrderID AS order_id, f.ItemID AS item_id,
       CONVERT(char(10), d.FullDate, 23) AS order_date,
       d.CalendarYear AS year, d.MonthNumber AS month,
       f.OrderStatusKey AS status_key, st.StatusVietnamese AS status_name,
       f.StoreKey AS store_id, s.StoreName AS store_name, s.StoreState AS store_state,
       f.StaffKey AS staff_id, sf.StaffName AS staff_name,
       f.CustomerKey AS customer_id, c.CustomerState AS customer_state,
       c.CustomerCity AS customer_city,
       f.ProductKey AS product_id, p.ProductName AS product_name,
       p.BrandName AS brand_name, p.CategoryName AS category_name,
       p.ModelYear AS model_year, f.Quantity AS quantity,
       f.GrossAmount AS gross_amount, f.DiscountAmount AS discount_amount,
       f.NetAmount AS net_amount
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
JOIN analytics.DimOrderStatus AS st ON st.OrderStatusKey = f.OrderStatusKey
JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
JOIN analytics.DimStaff AS sf ON sf.StaffKey = f.StaffKey
JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
LEFT JOIN analytics.DimCustomer AS c ON c.CustomerKey = f.CustomerKey
ORDER BY d.FullDate, f.OrderID, f.ItemID;
'@

$inventoryQuery = @'
SELECT s.StoreKey AS store_id, s.StoreName AS store_name,
       p.ProductKey AS product_id, p.ProductName AS product_name,
       p.BrandName AS brand_name, p.CategoryName AS category_name,
       CASE WHEN i.ProductKey IS NULL THEN CAST(0 AS bit) ELSE CAST(1 AS bit) END AS has_stock_row,
       i.OnHandQuantity AS on_hand_quantity
FROM analytics.DimStore AS s
CROSS JOIN analytics.DimProduct AS p
LEFT JOIN analytics.FactInventory AS i
  ON i.StoreKey = s.StoreKey AND i.ProductKey = p.ProductKey
ORDER BY s.StoreKey, p.ProductKey;
'@

try {
    Write-Output 'Đọc dữ liệu BikeStores ở chế độ chỉ đọc...'
    $connection.Open()
    $sales = Get-QueryRows -Connection $connection -Query $salesQuery
    $inventory = Get-QueryRows -Connection $connection -Query $inventoryQuery
    if ($sales.Count -ne 4722 -or $inventory.Count -ne 963) {
        throw "Kích thước dữ liệu khác bộ mẫu đã kiểm tra (sales=$($sales.Count), inventory=$($inventory.Count)); đã dừng để tránh tạo dashboard sai."
    }

    $data = [ordered]@{
        generated_at = (Get-Date).ToString('dd/MM/yyyy HH:mm')
        source = 'BikeStores SQL Server database'
        sales = $sales
        inventory = $inventory
    }
    $json = ConvertTo-Json -InputObject $data -Depth 8 -Compress
    $json = $json.Replace('<', '\u003c').Replace('>', '\u003e').Replace('&', '\u0026')
    $template = [System.IO.File]::ReadAllText($templatePath, [System.Text.Encoding]::UTF8)
    $marker = '__BIKESTORES_DATA_JSON__'
    if (($template.Split(@($marker), [System.StringSplitOptions]::None)).Length -ne 2) {
        throw 'Dashboard data marker must occur exactly once in the template.'
    }
    $html = $template.Replace($marker, $json)
    $utf8WithoutBom = New-Object System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($outputPath, $html, $utf8WithoutBom)

    Write-Output ("Dòng bán hàng: {0}; tổ hợp tồn kho: {1}." -f $sales.Count, $inventory.Count)
    Write-Output ("Dashboard đã cập nhật: {0}" -f $outputPath)
    Start-Process -FilePath $outputPath
}
catch {
    Write-Output ('Không cập nhật được dashboard: ' + $_.Exception.Message)
    Write-Output 'Không có thao tác ghi hoặc xóa dữ liệu nào trên SQL Server.'
    exit 1
}
finally {
    if ($null -ne $connection) {
        if ($connection.State -ne [System.Data.ConnectionState]::Closed) { $connection.Close() }
        $connection.Dispose()
    }
}
