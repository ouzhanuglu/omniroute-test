param(
    [string]$BaseUrl = "https://omniroute-85931e52.tail9ce14b.ts.net",
    [string]$EvalSuitePath = ".\golden-set.json",
    [int]$TimeoutSec = 60,
    [switch]$ShowResponses
)

$ErrorActionPreference = "Continue"
$BaseUrl = $BaseUrl.TrimEnd("/")

function Write-Section {
    param([string]$Title)
    Write-Host ""
    Write-Host "==== $Title ====" -ForegroundColor Cyan
}

function Invoke-ChatCompletion {
    param(
        [string]$BaseUrl,
        [string]$Model,
        [array]$Messages,
        [int]$TimeoutSec
    )

    $body = @{
        model = $Model
        messages = $Messages
        stream = $false
    } | ConvertTo-Json -Depth 20

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $response = Invoke-RestMethod `
            -Uri "$BaseUrl/v1/chat/completions" `
            -Method Post `
            -ContentType "application/json" `
            -Body $body `
            -TimeoutSec $TimeoutSec

        $sw.Stop()

        $content = ""

        if ($response.choices -and $response.choices.Count -gt 0) {
            if ($response.choices[0].message.content) {
                $content = [string]$response.choices[0].message.content
            }
            elseif ($response.choices[0].text) {
                $content = [string]$response.choices[0].text
            }
        }

        $promptTokens = $response.usage.prompt_tokens
        $completionTokens = $response.usage.completion_tokens
        $totalTokens = $response.usage.total_tokens

        return [PSCustomObject]@{
            Success = $true
            LatencyMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 2)
            Content = $content
            Error = $null
            PromptTokens = $promptTokens
            CompletionTokens = $completionTokens
            TotalTokens = $totalTokens
            Raw = $response
        }
    }
    catch {
        $sw.Stop()

        return [PSCustomObject]@{
            Success = $false
            LatencyMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 2)
            Content = ""
            Error = $_.Exception.Message
            PromptTokens = $null
            CompletionTokens = $null
            TotalTokens = $null
            Raw = $null
        }
    }
}

function Test-ExpectedResult {
    param(
        [string]$Content,
        [string]$Strategy,
        [string]$ExpectedValue
    )

    switch ($Strategy.ToLower()) {
        "contains" {
            return $Content.ToLower().Contains($ExpectedValue.ToLower())
        }

        "regex" {
            return [regex]::IsMatch($Content, $ExpectedValue, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)
        }

        "exact" {
            return $Content.Trim() -eq $ExpectedValue.Trim()
        }

        default {
            throw "Unsupported expected strategy: $Strategy"
        }
    }
}

function Get-Grade {
    param([double]$PassRate)

    if ($PassRate -ge 95) { return "Excellent" }
    if ($PassRate -ge 80) { return "Good" }
    if ($PassRate -ge 60) { return "Medium" }
    return "Poor"
}

if (-not (Test-Path $EvalSuitePath)) {
    Write-Host "Eval suite file not found: $EvalSuitePath" -ForegroundColor Red
    exit 1
}

try {
    $suite = Get-Content $EvalSuitePath -Raw | ConvertFrom-Json
}
catch {
    Write-Host "Failed to parse eval suite JSON: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

if (-not $suite.cases -or $suite.cases.Count -eq 0) {
    Write-Host "No eval cases found in: $EvalSuitePath" -ForegroundColor Red
    exit 1
}

Write-Section "Eval Suite"
Write-Host "Name       : $($suite.name)"
Write-Host "Format     : $($suite.format)"
Write-Host "Cases      : $($suite.cases.Count)"
Write-Host "Base URL   : $BaseUrl"
Write-Host "Endpoint   : /v1/chat/completions"

$results = @()
$caseNumber = 0

Write-Section "Running Cases"

foreach ($case in $suite.cases) {
    $caseNumber++

    $model = if ($case.model) { $case.model } else { "auto" }
    $messages = @($case.input.messages)

    Write-Host ""
    Write-Host "[$caseNumber/$($suite.cases.Count)] $($case.name)" -ForegroundColor White
    Write-Host "Model: $model"

    $result = Invoke-ChatCompletion `
        -BaseUrl $BaseUrl `
        -Model $model `
        -Messages $messages `
        -TimeoutSec $TimeoutSec

    if (-not $result.Success) {
        Write-Host "FAIL request error in $($result.LatencyMs) ms" -ForegroundColor Red
        Write-Host "Error: $($result.Error)" -ForegroundColor DarkGray

        $results += [PSCustomObject]@{
            Name = $case.name
            Model = $model
            Passed = $false
            Strategy = $case.expected.strategy
            Expected = $case.expected.value
            LatencyMs = $result.LatencyMs
            PromptTokens = $result.PromptTokens
            CompletionTokens = $result.CompletionTokens
            TotalTokens = $result.TotalTokens
            Error = $result.Error
            Response = ""
        }

        continue
    }

    try {
        $passed = Test-ExpectedResult `
            -Content $result.Content `
            -Strategy $case.expected.strategy `
            -ExpectedValue $case.expected.value
    }
    catch {
        $passed = $false
        $result.Error = $_.Exception.Message
    }

    if ($passed) {
        Write-Host "PASS $($result.LatencyMs) ms" -ForegroundColor Green
    }
    else {
        Write-Host "FAIL $($result.LatencyMs) ms" -ForegroundColor Red
        Write-Host "Expected [$($case.expected.strategy)]: $($case.expected.value)" -ForegroundColor Yellow
    }

    if ($result.TotalTokens -ne $null) {
        Write-Host "Tokens: $($result.PromptTokens) prompt + $($result.CompletionTokens) completion = $($result.TotalTokens) total" -ForegroundColor DarkGray
    }

    if ($ShowResponses -or -not $passed) {
        Write-Host "Response:" -ForegroundColor DarkGray
        Write-Host $result.Content
    }

    $results += [PSCustomObject]@{
        Name = $case.name
        Model = $model
        Passed = $passed
        Strategy = $case.expected.strategy
        Expected = $case.expected.value
        LatencyMs = $result.LatencyMs
        PromptTokens = $result.PromptTokens
        CompletionTokens = $result.CompletionTokens
        TotalTokens = $result.TotalTokens
        Error = $result.Error
        Response = $result.Content
    }

    Start-Sleep -Milliseconds 300
}

Write-Section "Summary"

$total = $results.Count
$passedCount = ($results | Where-Object { $_.Passed -eq $true }).Count
$failedCount = $total - $passedCount
$passRate = if ($total -gt 0) { [math]::Round(($passedCount / $total) * 100, 2) } else { 0 }

$latencies = $results | Where-Object { $_.LatencyMs -ne $null } | Select-Object -ExpandProperty LatencyMs

if ($latencies.Count -gt 0) {
    $avgLatency = [math]::Round(($latencies | Measure-Object -Average).Average, 2)
    $minLatency = [math]::Round(($latencies | Measure-Object -Minimum).Minimum, 2)
    $maxLatency = [math]::Round(($latencies | Measure-Object -Maximum).Maximum, 2)
}
else {
    $avgLatency = $null
    $minLatency = $null
    $maxLatency = $null
}

$tokenResults = $results | Where-Object { $_.TotalTokens -ne $null }
$totalTokens = 0
$totalPromptTokens = 0
$totalCompletionTokens = 0

foreach ($result in $tokenResults) {
    if ($result.TotalTokens -ne $null) { $totalTokens += $result.TotalTokens }
    if ($result.PromptTokens -ne $null) { $totalPromptTokens += $result.PromptTokens }
    if ($result.CompletionTokens -ne $null) { $totalCompletionTokens += $result.CompletionTokens }
}

Write-Host "Total      : $total"
Write-Host "Passed     : $passedCount" -ForegroundColor Green
Write-Host "Failed     : $failedCount" -ForegroundColor $(if ($failedCount -eq 0) { "Green" } else { "Red" })
Write-Host "Pass Rate  : $passRate%"
Write-Host "Grade      : $(Get-Grade -PassRate $passRate)"
Write-Host "Avg Latency: $avgLatency ms"
Write-Host "Min Latency: $minLatency ms"
Write-Host "Max Latency: $maxLatency ms"

if ($totalTokens -gt 0) {
    Write-Host ""
    Write-Host "Token Usage:"
    Write-Host "  Prompt Tokens    : $totalPromptTokens"
    Write-Host "  Completion Tokens: $totalCompletionTokens"
    Write-Host "  Total Tokens     : $totalTokens"
    if ($passedCount -gt 0) {
        $avgTokensPerTest = [math]::Round($totalTokens / $passedCount, 2)
        Write-Host "  Avg per Test     : $avgTokensPerTest"
    }
}

Write-Section "Result Table"

$results |
    Select-Object Name, Model, Passed, LatencyMs, PromptTokens, CompletionTokens, TotalTokens, Strategy, Expected |
    Format-Table -AutoSize

if ($failedCount -gt 0) {
    Write-Section "Failed Cases"

    $results |
        Where-Object { $_.Passed -eq $false } |
        ForEach-Object {
            Write-Host ""
            Write-Host $_.Name -ForegroundColor Red
            Write-Host "Expected [$($_.Strategy)]: $($_.Expected)" -ForegroundColor Yellow
            Write-Host "Latency: $($_.LatencyMs) ms | Tokens: $($_.TotalTokens)" -ForegroundColor DarkGray

            if ($_.Error) {
                Write-Host "Error: $($_.Error)" -ForegroundColor DarkGray
            }

            if ($_.Response) {
                Write-Host "Response:"
                Write-Host $_.Response
            }
        }
}