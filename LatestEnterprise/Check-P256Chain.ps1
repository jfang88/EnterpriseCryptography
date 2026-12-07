<#
.SYNOPSIS
    Check-P256Chain.ps1  v1.1  (IT Advisory ITA-2026-12-01)
    Checks public TLS certificate chains for CA certificates with a P-256 key
    (Chrome distrust from 15 March 2027) and reports certificate expiry.

.DESCRIPTION
    Read-only: opens a TLS connection, reads the certificates, changes nothing.
    Certificate errors (expired, untrusted, wrong name) are ignored so the chain can still be read.

    Checks every CA certificate in the chain, including the root. The chain is built by the
    operating system from what the server sends plus the local trust store; on Windows it also
    downloads missing issuer certificates (Authority Information Access), as browsers do.
    As a fallback the root's name is compared with the known P-256 roots in -P256Roots.

    Output: one object per host, with the same columns as check-p256-chain.sh:
      Host, LeafExpiry, LeafKey, IssuingCA, RootCA, RootKey, P256CAInChain, Detail
    P256CAInChain is YES (fix needed), no, or CHECK (root could not be verified).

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

    function Get-CN([string] $Name) {
        if ($Name -match '(?:^|,\s*)CN=("[^"]*"|[^,]*)') { return $Matches[1].Trim('"') }
        return $Name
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
}

process {
    foreach ($t in $Target) {
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        $t = $t.Trim()
        $hostName = $t; $port = 443
        if ($t -match '^(.+):(\d+)$') { $hostName = $Matches[1]; $port = [int]$Matches[2] }
        $label = "${hostName}:$port"

        try { $result = Get-Chain $hostName $port }
        catch {
            [pscustomobject]@{ Host = $label; LeafExpiry = 'ERROR'; LeafKey = ''; IssuingCA = ''; RootCA = ''; RootKey = ''
                               P256CAInChain = ''; Detail = "could not connect or no certificate returned: $($_.Exception.Message)" }
            continue
        }

        $certs = @($result.Certs)
        $leaf = $certs[0]
        $top = $certs[$certs.Count - 1]
        $flag = 'no'; $detail = @()

        # Every CA certificate in the chain (intermediates, cross-signs and the root if it was reached)
        for ($i = 1; $i -lt $certs.Count; $i++) {
            if ((Get-KeyType $certs[$i]) -eq 'P-256') {
                $flag = 'YES'
                $kind = if ($certs[$i].Subject -eq $certs[$i].Issuer) { 'P-256 root' } else { 'P-256 CA' }
                $detail += "${kind}: $(Get-CN $certs[$i].Subject)"
            }
        }

        $reachedRoot = ($certs.Count -gt 1) -and ($top.Subject -eq $top.Issuer) -and (-not $result.Partial)
        if ($reachedRoot) { $rootName = $top.Subject; $rootKey = Get-KeyType $top }
        else { $rootName = $top.Issuer; $rootKey = 'not found' }

        # Fallback: known P-256 root names
        # the name may be in CN or OU (GlobalSign ECC Root CA - R4 has it in OU)
        if ($flag -ne 'YES' -and $rootName -match "(?:^|,\s*)(?:CN|OU)=$rootPattern(?:,|$)") {
            $flag = 'YES'; $detail += "known P-256 root: $($Matches[1])"
        }
        if (-not $reachedRoot -and $flag -eq 'no') {
            $flag = 'CHECK'; $detail += 'root not in trust store and not downloadable; check manually'
        }

        [pscustomobject]@{
            Host          = $label
            LeafExpiry    = $leaf.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm') + ' UTC'
            LeafKey       = Get-KeyType $leaf
            IssuingCA     = $leaf.Issuer
            RootCA        = $rootName
            RootKey       = $rootKey
            P256CAInChain = $flag
            Detail        = ($detail -join ' | ')
        }
    }
}
