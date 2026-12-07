<#
.SYNOPSIS
    Check-P256Chain.ps1  v2.0  (IT Advisory ITA-2026-12-01)
    Checks public TLS certificate chains for CA certificates with a P-256 key
    (Chrome distrust from 15 March 2027) and reports certificate expiry.

.DESCRIPTION
    Read-only: opens a TLS connection, reads the certificates, changes nothing.
    Certificate errors (expired, untrusted, wrong name) are ignored so the chain can still be read.

    Checks every CA certificate in the chain, including the root. The chain is built by the
    operating system from what the server sends plus the local trust store; on Windows it also
    downloads missing issuer certificates (Authority Information Access), as browsers do.
    As a fallback the root's name is compared with the known P-256 roots in -P256Roots.

    Output: one object per host, OK and not OK, sorted worst first, with the same columns as
    check-p256-chain.sh:
      Status, Name, CheckedFrom, Expires, ServerKey, IssuingCA, RootCA, RootKey, P256CAFound, CTLogCAs, Notes
    Status is FIX NEEDED, CHECK BY HAND, NOT CHECKED (could not connect) or OK.
    CTLogCAs is always empty here: Certificate Transparency lookups (--domain) are in the bash script only.

    Needs: Windows PowerShell 5.1 (.NET Framework 4.7.2+) or PowerShell 7+ (Windows, macOS, Linux).
    No modules or extra tools.

.EXAMPLE
    .\Check-P256Chain.ps1 www.example.com
.EXAMPLE
    Get-Content hostnames.txt | .\Check-P256Chain.ps1 | Export-Csv p256-results.csv -NoTypeInformation
.EXAMPLE
    .\Check-P256Chain.ps1 portal.example.com:8443, api.example.com | Format-Table -AutoSize
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, ValueFromPipeline = $true, Position = 0)]
    [string[]] $Target,
    [string[]] $P256Roots = @('Amazon Root CA 3', 'GlobalSign ECC Root CA - R4', 'e-Szigno Root CA 2017'),
    [int] $TimeoutSeconds = 10
)

begin {
    # DER-encoded curve OIDs, as found in a certificate's public key parameters
    $Curves = @{
        '06082A8648CE3D030107' = 'P-256'   # prime256v1 / secp256r1
        '06052B81040022'       = 'P-384'   # secp384r1
        '06052B81040023'       = 'P-521'   # secp521r1
    }

    function Get-KeyType([System.Security.Cryptography.X509Certificates.X509Certificate2] $Cert) {
        $oid = $Cert.PublicKey.Oid.Value
        if ($oid -eq '1.2.840.10045.2.1') {
            $hex = ($Cert.PublicKey.EncodedParameters.RawData | ForEach-Object { $_.ToString('X2') }) -join ''
            if ($Curves.ContainsKey($hex)) { return $Curves[$hex] }
            return "EC ($hex)"
        }
        if ($oid -eq '1.2.840.113549.1.1.1') {
            $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Cert)
            return "RSA-$($rsa.KeySize)"
        }
        return $Cert.PublicKey.Oid.FriendlyName
    }

    function Get-CALabel([string] $Name) {
        # "CN=WE1, O=Google Trust Services, C=US" -> "WE1 (Google Trust Services)"
        $cn = ''; $o = ''; $ou = ''
        if ($Name -match '(?:^|,\s*)CN=("[^"]*"|[^,]*)') { $cn = $Matches[1].Trim('"') }
        if ($Name -match '(?:^|,\s*)O=("[^"]*"|[^,]*)')  { $o  = $Matches[1].Trim('"') }
        if ($Name -match '(?:^|,\s*)OU=("[^"]*"|[^,]*)') { $ou = $Matches[1].Trim('"') }
        $label = $cn
        if (-not $label -or ($ou -and $cn -eq $o)) { $label = if ($ou) { $ou } else { $cn } }
        if (-not $label) { $label = $o }
        if ($o -and $o -ne $label) { $label = "$label ($o)" }
        return $label
    }

    function New-Row($Status, $Name, $From, $Expires, $ServerKey, $Issuing, $Root, $RootKey, $P256, $Notes) {
        [pscustomobject]@{
            Status = $Status; Name = $Name; CheckedFrom = $From; Expires = $Expires; ServerKey = $ServerKey
            IssuingCA = $Issuing; RootCA = $Root; RootKey = $RootKey; P256CAFound = $P256; CTLogCAs = ''; Notes = $Notes
        }
    }

    function Get-Chain([string] $HostName, [int] $Port) {
        # Returns the certificates of the chain as the OS builds it (leaf first), plus whether it reached a root.
        $script:captured = $null
        $callback = [System.Net.Security.RemoteCertificateValidationCallback] {
            param($sender, $certificate, $chain, $errors)
            $list = @()
            foreach ($e in $chain.ChainElements) {
                $list += New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $e.Certificate.RawData)
            }
            if ($list.Count -eq 0 -and $certificate) {
                $list += New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $certificate.GetRawCertData())
            }
            $partial = $false
            foreach ($s in $chain.ChainStatus) { if ($s.Status -eq 'PartialChain') { $partial = $true } }
            $script:captured = [pscustomobject]@{ Certs = $list; Partial = $partial }
            return $true   # read the chain even if it is not trusted
        }

        $protocols = [System.Security.Authentication.SslProtocols]::Tls12
        try { $protocols = $protocols -bor [System.Security.Authentication.SslProtocols]'Tls13' } catch { }

        $lastError = 'no certificate returned'
        foreach ($p in (@($protocols, [System.Security.Authentication.SslProtocols]::Tls12) | Select-Object -Unique)) {
            $tcp = New-Object System.Net.Sockets.TcpClient
            try {
                $connect = $tcp.BeginConnect($HostName, $Port, $null, $null)
                if (-not $connect.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)) { throw "timeout connecting to ${HostName}:$Port" }
                $tcp.EndConnect($connect)
                $tcp.ReceiveTimeout = $TimeoutSeconds * 1000
                $tcp.SendTimeout = $TimeoutSeconds * 1000
                $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $callback)
                try { $ssl.AuthenticateAsClient($HostName, $null, $p, $false) } finally { $ssl.Dispose() }
                if ($script:captured) { return $script:captured }
            } catch {
                if ($script:captured) { return $script:captured }
                $lastError = $_.Exception.GetBaseException().Message
            } finally { $tcp.Dispose() }
        }
        throw $lastError
    }

    $rootPattern = '(' + (($P256Roots | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'
    $rows = New-Object System.Collections.Generic.List[object]
}

process {
    foreach ($t in $Target) {
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        $t = $t.Trim()
        $hostName = $t; $port = 443
        if ($t -match '^(.+):(\d+)$') { $hostName = $Matches[1]; $port = [int]$Matches[2] }
        $label = if ($port -eq 443) { $hostName } else { "${hostName}:$port" }
        Write-Host "Checking $label" -ForegroundColor DarkGray

        try { $result = Get-Chain $hostName $port }
        catch {
            $rows.Add((New-Row 'NOT CHECKED' $label 'server not reachable' '' '' '' '' '' '' `
                "Could not connect within ${TimeoutSeconds}s or no certificate returned ($($_.Exception.Message)). Check the name and port, or run from a network that reaches it."))
            continue
        }

        $certs = @($result.Certs)
        $leaf = $certs[0]
        $top = $certs[$certs.Count - 1]
        $status = 'OK'; $p256 = @(); $notes = ''

        # Every CA certificate in the chain (intermediates, cross-signs and the root if it was reached)
        for ($i = 1; $i -lt $certs.Count; $i++) {
            if ((Get-KeyType $certs[$i]) -eq 'P-256') {
                $status = 'FIX NEEDED'
                $kind = if ($certs[$i].Subject -eq $certs[$i].Issuer) { ' (root)' } else { '' }
                $p256 += "$(Get-CALabel $certs[$i].Subject)$kind"
            }
        }

        $reachedRoot = ($certs.Count -gt 1) -and ($top.Subject -eq $top.Issuer) -and (-not $result.Partial)
        if ($reachedRoot) { $rootName = $top.Subject; $rootKey = Get-KeyType $top }
        else { $rootName = $top.Issuer; $rootKey = 'not found' }

        # Fallback: known P-256 root names
        # the name may be in CN or OU (GlobalSign ECC Root CA - R4 has it in OU)
        if ($status -ne 'FIX NEEDED' -and $rootName -match "(?:^|,\s*)(?:CN|OU)=$rootPattern(?:,|$)") {
            $status = 'FIX NEEDED'; $p256 += "$($Matches[1]) (root, known by name)"
        }
        if (-not $reachedRoot -and $status -eq 'OK') {
            $status = 'CHECK BY HAND'
            $notes = "Root CA not in this computer's trust store and could not be downloaded: check it against advisory section 4."
        }
        if ($status -eq 'FIX NEEDED') {
            $notes = 'Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA).'
        }

        $rows.Add((New-Row $status $label 'live server' $leaf.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd') `
            (Get-KeyType $leaf) (Get-CALabel $leaf.Issuer) (Get-CALabel $rootName) $rootKey ($p256 -join '; ') $notes))
    }
}

end {
    # Worst first, then by name
    $rank = @{ 'FIX NEEDED' = 1; 'CHECK BY HAND' = 2; 'NOT CHECKED' = 3; 'OK' = 4 }
    $rows | Sort-Object @{ Expression = { $rank[$_.Status] } }, Name
    $counts = ($rows | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
    Write-Host "Done: $($rows.Count) hosts. $counts" -ForegroundColor DarkGray
}
