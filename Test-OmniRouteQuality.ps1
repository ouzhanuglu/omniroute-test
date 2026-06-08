param(
    [string]$BaseUrl = "https://omniroute-85931e52.tail9ce14b.ts.net",
    [string]$Model = "auto",
    [int]$Samples = 5,
    [int]$TimeoutSec = 60,
    [string[]]$Endpoints = @("chat", "responses", "completions", "embeddings", "search")
)

$ErrorActionPreference = "Continue"
$BaseUrl = $BaseUrl.TrimEnd("/")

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

function Invoke-TimedJsonRequest {
    param(
        [string]$Uri,
        [string]$Body,
        [int]$TimeoutSec
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $response = Invoke-RestMethod `
            -Uri $Uri `
            -Method Post `
            -ContentType "application/json" `
            -Body $Body `
            -TimeoutSec $TimeoutSec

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

function New-RequestBody {
    param(
        [string]$Endpoint,
        [string]$Model
    )

    switch ($Endpoint.ToLower()) {
        "chat" {
            return @{
                model = $Model
                messages = @(
                    @{
                        role = "user"
                        content = "Reply with only: ok"
                    }
                )
                stream = $false
                max_tokens = 8
            } | ConvertTo-Json -Depth 20
        }

        "responses" {
            return @{
                model = $Model
                input = "Reply with only: ok"
                stream = $false
                max_output_tokens = 8
            } | ConvertTo-Json -Depth 20
        }

        "completions" {
            return @{
                model = $Model
                prompt = "Reply with only: ok"
                max_tokens = 8
                stream = $false
            } | ConvertTo-Json -Depth 20
        }

        "messages" {
            return @{
                model = $Model
                messages = @(
                    @{
                        role = "user"
                        content = "Reply with only: ok"
                    }
                )
                max_tokens = 8
                stream = $false
            } | ConvertTo-Json -Depth 20
        }

        "embeddings" {
            return @{
                model = $Model
                input = "connection quality test"
            } | ConvertTo-Json -Depth 20
        }

        "search" {
            return @{
                model = $Model
                query = "connection test"
            } | ConvertTo-Json -Depth 20
        }

        default {
            throw "Unknown endpoint type: $Endpoint"
        }
    }
}

function Get-EndpointPath {
    param([string]$Endpoint)

    switch ($Endpoint.ToLower()) {
        "chat" { return "/v1/chat/completions" }
        "responses" { return "/v1/responses" }
        "completions" { return "/v1/completions" }
        "messages" { return "/v1/messages" }
        "embeddings" { return "/v1/embeddings" }
        "images" { return "/v1/images/generations" }
        "image-edits" { return "/v1/images/edits" }
        "audio-transcriptions" { return "/v1/audio/transcriptions" }
        "audio-speech" { return "/v1/audio/speech" }
        "music" { return "/v1/music/generations" }
        "videos" { return "/v1/videos/generations" }
        "search" { return "/v1/search" }
        "rerank" { return "/v1/rerank" }
        "moderations" { return "/v1/moderations" }
        default { throw "Unknown endpoint type: $Endpoint" }
    }
}

function Test-EndpointQuality {
    param(
        [string]$Endpoint,
        [string]$BaseUrl,
        [string]$Model,
        [int]$Samples,
        [int]$TimeoutSec
    )

    $path = Get-EndpointPath -Endpoint $Endpoint
    $url = "$BaseUrl$path"

    Write-Section "$Endpoint endpoint"
    Write-Host "URL: $url"

    $latencies = New-Object System.Collections.Generic.List[double]
    $failures = 0

    for ($i = 1; $i -le $Samples; $i++) {
        try {
            $body = New-RequestBody -Endpoint $Endpoint -Model $Model
        }
        catch {
            Write-Host "Skipping $Endpoint : $($_.Exception.Message)" -ForegroundColor Yellow
            return $null
        }

        $result = Invoke-TimedJsonRequest `
            -Uri $url `
            -Body $body `
            -TimeoutSec $TimeoutSec

        if ($result.Success) {
            $latencies.Add([double]$result.LatencyMs)
            Write-Host "[$i/$Samples] OK     $($result.LatencyMs) ms" -ForegroundColor Green
        }
        else {
            $failures++
            Write-Host "[$i/$Samples] FAILED $($result.LatencyMs) ms" -ForegroundColor Red
            Write-Host "    $($result.Error)" -ForegroundColor DarkGray
        }

        Start-Sleep -Milliseconds 300
    }

    $success = $latencies.Count
    $successRate = if ($Samples -gt 0) {
        [math]::Round(($success / $Samples) * 100, 2)
    }
    else {
        0
    }

    if ($success -gt 0) {
        $avg = [math]::Round(($latencies | Measure-Object -Average).Average, 2)
        $min = [math]::Round(($latencies | Measure-Object -Minimum).Minimum, 2)
        $max = [math]::Round(($latencies | Measure-Object -Maximum).Maximum, 2)
        $p95 = Get-Percentile -Values $latencies.ToArray() -Percentile 95
    }
    else {
        $avg = $null
        $min = $null
        $max = $null
        $p95 = $null
    }

    $score = 100

    $score -= (100 - $successRate) * 1.5

    if ($avg -ne $null) {
        if ($avg -gt 1000) { $score -= 5 }
        if ($avg -gt 3000) { $score -= 10 }
        if ($avg -gt 7000) { $score -= 20 }
    }
    else {
        $score = 0
    }

    if ($p95 -ne $null) {
        if ($p95 -gt 5000) { $score -= 10 }
        if ($p95 -gt 10000) { $score -= 20 }
    }

    if ($score -lt 0) { $score = 0 }
    $score = [math]::Round($score, 1)

    return [PSCustomObject]@{
        Endpoint = $Endpoint
        Path = $path
        Samples = $Samples
        Success = $success
        Failed = $failures
        SuccessRate = "$successRate%"
        AvgMs = $avg
        MinMs = $min
        MaxMs = $max
        P95Ms = $p95
        Score = $score
    }
}

Write-Section "Target"

try {
    $uriObj = [System.Uri]$BaseUrl
    Write-Host "Base URL : $BaseUrl"
    Write-Host "Host     : $($uriObj.Host)"
    Write-Host "Model    : $Model"
    Write-Host "Samples  : $Samples"
}
catch {
    Write-Host "Invalid BaseUrl: $BaseUrl" -ForegroundColor Red
    exit 1
}

Write-Section "DNS Test"

try {
    $dnsStart = [System.Diagnostics.Stopwatch]::StartNew()
    $dns = Resolve-DnsName $uriObj.Host -ErrorAction Stop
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

$port = if ($uriObj.Port -gt 0) {
    $uriObj.Port
}
elseif ($uriObj.Scheme -eq "https") {
    443
}
else {
    80
}

try {
    $tcp = Test-NetConnection -ComputerName $uriObj.Host -Port $port -InformationLevel Detailed

    if ($tcp.TcpTestSucceeded) {
        Write-Host "TCP OK: $($uriObj.Host):$port" -ForegroundColor Green
    }
    else {
        Write-Host "TCP FAILED: $($uriObj.Host):$port" -ForegroundColor Red
    }
}
catch {
    Write-Host "TCP TEST ERROR: $($_.Exception.Message)" -ForegroundColor Red
}

$results = @()

foreach ($endpoint in $Endpoints) {
    $result = Test-EndpointQuality `
        -Endpoint $endpoint `
        -BaseUrl $BaseUrl `
        -Model $Model `
        -Samples $Samples `
        -TimeoutSec $TimeoutSec

    if ($null -ne $result) {
        $results += $result
    }
}

Write-Section "Final Summary"

$results | Format-Table -AutoSize

if ($results.Count -gt 0) {
    $validScores = $results | Where-Object { $_.Score -ne $null } | Select-Object -ExpandProperty Score

    if ($validScores.Count -gt 0) {
        $overall = [math]::Round(($validScores | Measure-Object -Average).Average, 1)

        Write-Host ""
        Write-Host "Overall Connection Quality Score: $overall / 100"

        if ($overall -ge 90) {
            Write-Host "Quality: Excellent" -ForegroundColor Green
        }
        elseif ($overall -ge 75) {
            Write-Host "Quality: Good" -ForegroundColor Green
        }
        elseif ($overall -ge 50) {
            Write-Host "Quality: Medium / Unstable" -ForegroundColor Yellow
        }
        else {
            Write-Host "Quality: Poor" -ForegroundColor Red
        }
    }
}