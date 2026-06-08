param(
    [string]$BaseUrl = "https://omniroute-85931e52.tail9ce14b.ts.net",
    [string]$Model = "auto",
    [int]$Samples = 10,
    [int]$TimeoutSec = 30
)

$ErrorActionPreference = "Continue"

function Write-Section {
    param([string]$Title)
    Write-Host ""
    Write-Host "==== $Title ====" -ForegroundColor Cyan
}

function Get-Percentile {
    param(
        [double[]]$Values,
        [double]$Percentile
    )

    if (-not $Values -or $Values.Count -eq 0) {
        return $null
    }

    $sorted = $Values | Sort-Object
    $index = [math]::Ceiling(($Percentile / 100) * $sorted.Count) - 1

    if ($index -lt 0) { $index = 0 }
    if ($index -ge $sorted.Count) { $index = $sorted.Count - 1 }

    return [math]::Round($sorted[$index], 2)
}

function Test-TcpPort {
    param(
        [string]$HostName,
        [int]$Port,
        [int]$TimeoutMs = 5000
    )

    $client = New-Object System.Net.Sockets.TcpClient
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $result = $client.BeginConnect($HostName, $Port, $null, $null)
        $success = $result.AsyncWaitHandle.WaitOne($TimeoutMs, $false)

        if (-not $success) {
            return @{
                Success = $false
                LatencyMs = $null
                Error = "TCP timeout"
            }
        }

        $client.EndConnect($result)
        $sw.Stop()

        return @{
            Success = $true
            LatencyMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 2)
            Error = $null
        }
    }
    catch {
        return @{
            Success = $false
            LatencyMs = $null
            Error = $_.Exception.Message
        }
    }
    finally {
        $client.Close()
    }
}

function Invoke-TimedRequest {
    param(
        [string]$Uri,
        [string]$Method = "GET",
        [hashtable]$Headers = @{},
        [string]$Body = $null,
        [int]$TimeoutSec = 30
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $params = @{
            Uri = $Uri
            Method = $Method
            TimeoutSec = $TimeoutSec
            Headers = $Headers
        }

        if ($Body -ne $null) {
            $params.Body = $Body
            $params.ContentType = "application/json"
        }

        $response = Invoke-RestMethod @params
        $sw.Stop()

        return @{
            Success = $true
            LatencyMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 2)
            Error = $null
            Response = $response
        }
    }
    catch {
        $sw.Stop()

        return @{
            Success = $false
            LatencyMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 2)
            Error = $_.Exception.Message
            Response = $null
        }
    }
}

try {
    $uriObj = [System.Uri]$BaseUrl
}
catch {
    Write-Host "Invalid BaseUrl: $BaseUrl" -ForegroundColor Red
    exit 1
}

$hostName = $uriObj.Host
$scheme = $uriObj.Scheme
$port = if ($uriObj.Port -gt 0) { $uriObj.Port } elseif ($scheme -eq "https") { 443 } else { 80 }

$BaseUrl = $BaseUrl.TrimEnd("/")

Write-Section "Target"
Write-Host "Base URL : $BaseUrl"
Write-Host "Host     : $hostName"
Write-Host "Scheme   : $scheme"
Write-Host "Port     : $port"
Write-Host "Samples  : $Samples"
Write-Host "Model    : $Model"

Write-Section "DNS Test"

try {
    $dnsStart = [System.Diagnostics.Stopwatch]::StartNew()
    $dns = Resolve-DnsName $hostName -ErrorAction Stop
    $dnsStart.Stop()

    Write-Host "DNS OK in $([math]::Round($dnsStart.Elapsed.TotalMilliseconds, 2)) ms" -ForegroundColor Green
    $dns | Where-Object { $_.IPAddress } | ForEach-Object {
        Write-Host "IP: $($_.IPAddress)"
    }
}
catch {
    Write-Host "DNS FAILED: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Section "TCP Test"

$tcp = Test-TcpPort -HostName $hostName -Port $port

if ($tcp.Success) {
    Write-Host "TCP OK in $($tcp.LatencyMs) ms" -ForegroundColor Green
}
else {
    Write-Host "TCP FAILED: $($tcp.Error)" -ForegroundColor Red
}

Write-Section "HTTP Models Test"

$modelsUrl = "$BaseUrl/v1/models"
$modelsResult = Invoke-TimedRequest -Uri $modelsUrl -Method "GET" -TimeoutSec $TimeoutSec

if ($modelsResult.Success) {
    Write-Host "GET /v1/models OK in $($modelsResult.LatencyMs) ms" -ForegroundColor Green
}
else {
    Write-Host "GET /v1/models FAILED in $($modelsResult.LatencyMs) ms" -ForegroundColor Yellow
    Write-Host $modelsResult.Error
}

Write-Section "Chat Completion Latency Test"

$latencies = New-Object System.Collections.Generic.List[double]
$failures = 0

for ($i = 1; $i -le $Samples; $i++) {
    $body = @{
        model = $Model
        messages = @(
            @{
                role = "user"
                content = "Reply with only: ok"
            }
        )
        stream = $false
        max_tokens = 8
    } | ConvertTo-Json -Depth 10

    $result = Invoke-TimedRequest `
        -Uri "$BaseUrl/v1/chat/completions" `
        -Method "POST" `
        -Body $body `
        -TimeoutSec $TimeoutSec

    if ($result.Success) {
        $latencies.Add([double]$result.LatencyMs)
        Write-Host "[$i/$Samples] OK     $($result.LatencyMs) ms" -ForegroundColor Green
    }
    else {
        $failures++
        Write-Host "[$i/$Samples] FAILED $($result.LatencyMs) ms - $($result.Error)" -ForegroundColor Red
    }

    Start-Sleep -Milliseconds 300
}

Write-Section "Summary"

$total = $Samples
$success = $latencies.Count
$successRate = if ($total -gt 0) { [math]::Round(($success / $total) * 100, 2) } else { 0 }

if ($success -gt 0) {
    $avg = [math]::Round(($latencies | Measure-Object -Average).Average, 2)
    $min = [math]::Round(($latencies | Measure-Object -Minimum).Minimum, 2)
    $max = [math]::Round(($latencies | Measure-Object -Maximum).Maximum, 2)
    $p95 = Get-Percentile -Values $latencies.ToArray() -Percentile 95

    Write-Host "Success Rate : $successRate%"
    Write-Host "Successful   : $success / $total"
    Write-Host "Failed       : $failures"
    Write-Host "Average      : $avg ms"
    Write-Host "Min          : $min ms"
    Write-Host "Max          : $max ms"
    Write-Host "P95          : $p95 ms"

    $score = 100

    if ($successRate -lt 100) { $score -= (100 - $successRate) * 1.2 }
    if ($avg -gt 1000) { $score -= 10 }
    if ($avg -gt 3000) { $score -= 20 }
    if ($p95 -gt 5000) { $score -= 20 }
    if ($max -gt 10000) { $score -= 15 }

    if ($score -lt 0) { $score = 0 }
    $score = [math]::Round($score, 1)

    Write-Host ""
    Write-Host "Connection Quality Score: $score / 100"

    if ($score -ge 90) {
        Write-Host "Quality: Excellent" -ForegroundColor Green
    }
    elseif ($score -ge 75) {
        Write-Host "Quality: Good" -ForegroundColor Green
    }
    elseif ($score -ge 50) {
        Write-Host "Quality: Unstable / Medium" -ForegroundColor Yellow
    }
    else {
        Write-Host "Quality: Poor" -ForegroundColor Red
    }
}
else {
    Write-Host "No successful chat completion requests." -ForegroundColor Red
    Write-Host "Connection Quality Score: 0 / 100"
}