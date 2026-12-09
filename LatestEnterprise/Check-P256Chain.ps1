<#
.SYNOPSIS
    Check-P256Chain.ps1  v2.3  (IT Advisory ITA-2026-12-01)
    Windows version of check-p256-chain.sh v2.3: same checks, same rules, same CSV columns.

    Checks public TLS certificates for a CA with a P-256 key in the chain (Chrome distrusts these
    from 15 March 2027). Lists EVERY certificate checked, OK and not OK, with the worst first.
    Read-only: it reads certificates and changes nothing.

.DESCRIPTION
    Usage (the bash options in brackets):
      .\Check-P256Chain.ps1 -Domain example.com -OutFile p256-results.csv          [--domain, -o]
      .\Check-P256Chain.ps1 -DomainsFile domains.txt -OutFile p256-results.csv     [--domains-file]
      .\Check-P256Chain.ps1 www.example.com portal.example.com:8443 -OutFile p256-results.csv
      .\Check-P256Chain.ps1 -CtJson saved.json -OutFile p256-results.csv           [--ct-json]
      Get-Content hostnames.txt | .\Check-P256Chain.ps1 -OutFile p256-results.csv

    Several domains: -Domain example.com,example.co.uk (commas). Hosts can be separated by spaces.

    -OutFile FILE  writes the CSV to FILE, sorted worst first, and updates it after every row, so it
                   is usable while the check runs and if you stop it. Without -OutFile, the script
                   outputs one object per row, sorted worst first, at the end (pipe it to
                   Export-Csv or Format-Table).

    -Domain D      finds every UNEXPIRED public certificate for D and its subdomains in the
                   Certificate Transparency logs (crt.sh), then checks each hostname on it. If a
                   hostname cannot be reached from this computer (internal, firewalled, no longer in
                   DNS), its certificates in the CT logs are checked instead. Nothing is merged away:
                   a name with certificates from several CAs gets one row per CA (the newest
                   certificate from each), and wildcard names (*.D) are checked from the CT log copy,
                   one row per CA.

    Output columns (identical to the bash script; the CSV written with -OutFile is byte-for-byte the
    same format):
      status          FIX NEEDED | CHECK BY HAND | NOT CHECKED | OK
      name            hostname[:port], or *.wildcard name
      checked_from    live server | CT log copy (server not reachable) | CT log copy (wildcard)
                      | CT log copy (another CA for this name)
      expires         expiry date of the certificate checked (YYYY-MM-DD)
      server_key      key of the server certificate (a P-256 key here is fine on its own)
      issuing_ca      CA that signed the server certificate
      root_ca, root_key   the root CA the chain ends at, and its key
      p256_ca_found   the CA certificate(s) with a P-256 key, if any (the reason for FIX NEEDED)
      ct_log_cas      every CA with an unexpired certificate for this name in the CT logs
      notes           what to do next

    Needs: Windows PowerShell 5.1 (built into Windows 10, 11 and Server 2016+; .NET Framework 4.7.2
    or later) or PowerShell 7.2+ (Windows, macOS, Linux). Nothing else: no modules, no openssl, curl
    or awk. Network: outbound TCP to each host's TLS port (usually 443), HTTPS to crt.sh and HTTP to
    CA download addresses. Downloads use the system proxy; the TLS checks connect directly.

    Settings: the parameters below, or the same environment variables as the bash script
    (P256_ROOTS, P256_CAS, TRUST_BUNDLE, NO_DOWNLOAD=1, TIMEOUT, QUIET=1, CT_TIMEOUT, DL_TIMEOUT).
    A parameter wins over an environment variable.

    Differences from the bash script, by design:
    - Windows PowerShell 5.1 cannot see the certificates the server sent, only the chain Windows
      builds from them (which can add CA certificates Windows downloads and the root from the
      Windows store). PowerShell 7 reads exactly what the server sent, as the bash script does.
      Either way the verdict is the same except, rarely, for cross-signed chains.
    - The trust store is the Windows certificate store (Root and AuthRoot, machine and user) instead
      of a PEM bundle, unless -TrustBundle or TRUST_BUNDLE is set. If a root is not in the store,
      Windows is asked for it, as a browser would (Windows may fetch it from Windows Update).

.PARAMETER Target
    host[:port] to check. Accepts pipeline input (one per line from Get-Content).
.PARAMETER Domain
    Domain(s) to look up in the Certificate Transparency logs (crt.sh). Alias -d.
.PARAMETER DomainsFile
    Text file of domains, one per line; blank lines and # comments are ignored. Alias -f.
.PARAMETER CtJson
    crt.sh JSON file(s) saved from a browser, for when crt.sh is too slow for the script.
.PARAMETER OutFile
    CSV file to write, sorted worst first, updated after every row. Alias -o.
.PARAMETER PassThru
    With -OutFile, also output the row objects at the end.
.PARAMETER P256Roots
    Names of known P-256 roots (env P256_ROOTS, |-separated).
.PARAMETER P256CAs
    Names of known P-256 issuing CAs, used only when a certificate from the CT logs cannot be
    downloaded (env P256_CAS; default WE1, Google Trust Services).
.PARAMETER TrustBundle
    A PEM file of trusted roots, used instead of the Windows certificate store (env TRUST_BUNDLE).
.PARAMETER NoDownload
    Never download certificates: no CT log copies, no issuer downloads (env NO_DOWNLOAD=1).
.PARAMETER TimeoutSeconds
    Seconds to wait for each connection (env TIMEOUT, default 10).
.PARAMETER CtTimeoutSeconds
    Seconds to wait for each crt.sh domain lookup (env CT_TIMEOUT, default 300; large domains are slow).
.PARAMETER DownloadTimeoutSeconds
    Seconds to wait for each certificate download from crt.sh or a CA (env DL_TIMEOUT, default 60).
    Each download is tried 3 times.
.PARAMETER Quiet
    No progress messages (env QUIET=1).

.EXAMPLE
    .\Check-P256Chain.ps1 -Domain example.com -OutFile p256-results.csv
.EXAMPLE
    .\Check-P256Chain.ps1 www.example.com portal.example.com:8443 | Format-Table -AutoSize
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Check-P256Chain.ps1 -Domain example.com -OutFile p256-results.csv
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromPipeline = $true, Position = 0, ValueFromRemainingArguments = $true)]
    [string[]] $Target,
    [Alias('d')] [string[]] $Domain,
    [Alias('f')] [string] $DomainsFile,
    [string[]] $CtJson,
    [Alias('o', 'Out')] [string] $OutFile,
    [switch] $PassThru,
    [string[]] $P256Roots,
    [string[]] $P256CAs,
    [string] $TrustBundle,
    [switch] $NoDownload,
    [int] $TimeoutSeconds = 0,
    [int] $CtTimeoutSeconds = 0,
    [int] $DownloadTimeoutSeconds = 0,
    [switch] $Quiet
)

begin {
    if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
        Write-Error ("PowerShell is in $($ExecutionContext.SessionState.LanguageMode) mode (an application control " +
            "policy such as WDAC, AppLocker or Carbon Black), which blocks the .NET calls this script needs. Run it " +
            "on a computer without that policy, or use check-p256-chain.sh.")
        exit 2
    }
    $ScriptVersion = '2.3'
    $X509 = 'System.Security.Cryptography.X509Certificates.X509Certificate2'

    # ---- settings: parameter, else the bash script's environment variable, else the default ----
    function Get-Setting([string] $Name, [string] $Default) {
        $v = [Environment]::GetEnvironmentVariable($Name)
        if ([string]::IsNullOrEmpty($v)) { return $Default }
        return $v
    }
    if (-not $P256Roots) { $P256Roots = (Get-Setting 'P256_ROOTS' 'Amazon Root CA 3|GlobalSign ECC Root CA - R4|e-Szigno Root CA 2017') -split '\|' }
    if (-not $P256CAs) { $P256CAs = (Get-Setting 'P256_CAS' 'WE1') -split '\|' }
    if (-not $TrustBundle) { $TrustBundle = Get-Setting 'TRUST_BUNDLE' '' }
    if (-not $NoDownload -and (Get-Setting 'NO_DOWNLOAD' '0') -eq '1') { $NoDownload = [switch]$true }
    if (-not $Quiet -and (Get-Setting 'QUIET' '0') -eq '1') { $Quiet = [switch]$true }
    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = [int](Get-Setting 'TIMEOUT' '10') }
    if ($CtTimeoutSeconds -le 0) { $CtTimeoutSeconds = [int](Get-Setting 'CT_TIMEOUT' '300') }
    if ($DownloadTimeoutSeconds -le 0) { $DownloadTimeoutSeconds = [int](Get-Setting 'DL_TIMEOUT' '60') }
    $CtRetryWait = [int](Get-Setting 'CT_RETRY_WAIT' '15')
    $P256Roots = @($P256Roots | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim() })
    $P256CAs = @($P256CAs | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim() })
    $RootPattern = '(?:^|,\s*)(?:CN|OU)=(' + (($P256Roots | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?:,|$)'

    $IsCore = ($PSVersionTable.PSEdition -eq 'Core')
    $OnWindows = (-not $IsCore) -or ($IsWindows -eq $true)
    if (-not $IsCore) {
        # Windows PowerShell 5.1: allow TLS 1.2 for downloads (crt.sh refuses older versions)
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        } catch { }
    }

    function Say([string] $Text) { if (-not $Quiet) { Write-Host $Text } }

    function Resolve-UserPath([string] $Path) {
        # .NET file calls do not follow PowerShell's current location, so resolve it first
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    }

    # ---- state (the bash script's temporary files) ----
    $TargetSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $Wildcards = New-Object System.Collections.Generic.List[object]   # Name, Ca, Id
    $AllPairs = New-Object System.Collections.Generic.List[object]    # Ca, Name, Id from the CT logs
    $CtFailed = New-Object System.Collections.Generic.List[string]
    $Rows = New-Object System.Collections.Generic.List[object]
    $DlCache = @{}                                                      # URL -> byte[] or $false
    $script:ByName = $null
    $script:OutWarned = $false

    # ---- names and CSV ----------------------------------------------------------------
    function Get-CALabel([string] $Dn) {
        # distinguished name ("C=US, O=X, CN=Y" or "CN=Y, O=X, C=US") -> "Y (X)", as the bash script
        $dn = ([string]$Dn).Replace('\,', '%2C')
        $m = [regex]::Match($dn, '"[^"]*"')
        while ($m.Success) {   # a quoted value such as O="Example, Inc." keeps its comma
            $v = $m.Value.Substring(1, $m.Value.Length - 2).Replace(',', '%2C')
            $dn = $dn.Substring(0, $m.Index) + $v + $dn.Substring($m.Index + $m.Length)
            $m = [regex]::Match($dn, '"[^"]*"')
        }
        $cn = ''; $o = ''; $ou = ''
        foreach ($part in $dn.Split(',')) {
            $kv = $part.TrimStart(' ')
            if ($kv.StartsWith('CN=', [StringComparison]::Ordinal) -and $cn -eq '') { $cn = $kv.Substring(3) }
            elseif ($kv.StartsWith('O=', [StringComparison]::Ordinal) -and $o -eq '') { $o = $kv.Substring(2) }
            elseif ($kv.StartsWith('OU=', [StringComparison]::Ordinal) -and $ou -eq '') { $ou = $kv.Substring(3) }
        }
        $name = $cn
        if ($name -eq '' -or ($ou -ne '' -and $cn -ceq $o)) { if ($ou -ne '') { $name = $ou } else { $name = $cn } }
        if ($name -eq '') { $name = $o }
        if ($o -ne '' -and $o -cne $name) { $name = "$name ($o)" }
        return $name.Replace('%2C', ',')
    }

    $Header = 'status,name,checked_from,expires,server_key,issuing_ca,root_ca,root_key,p256_ca_found,ct_log_cas,notes'
    $Columns = $Header.Split(',')
    $Rank = @{ 'FIX NEEDED' = 1; 'CHECK BY HAND' = 2; 'NOT CHECKED' = 3; 'OK' = 4 }

    function Get-SortedRows {
        # worst first, then by name (ordinal, as `sort` in the C locale)
        $list = New-Object System.Collections.Generic.List[object]
        foreach ($r in $Rows) { $list.Add($r) }
        $cmp = [Comparison[object]] {
            param($a, $b)
            $x = $Rank[$a.status] - $Rank[$b.status]
            if ($x -ne 0) { return $x }
            return [string]::CompareOrdinal($a.name, $b.name)
        }
        $list.Sort($cmp)
        return , $list
    }

    function ConvertTo-CsvLine($Row) {
        $fields = foreach ($c in $Columns) { '"' + ([string]$Row.$c).Replace('"', '""') + '"' }
        return ($fields -join ',')
    }

    function Write-OutFile {
        # rewrite the -OutFile CSV, sorted worst first (written to a temporary file, then moved)
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append($Header).Append("`n")
        foreach ($r in (Get-SortedRows)) { [void]$sb.Append((ConvertTo-CsvLine $r)).Append("`n") }
        $tmp = "$script:OutPath.tmp"
        try {
            [IO.File]::WriteAllText($tmp, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
            Move-Item -LiteralPath $tmp -Destination $script:OutPath -Force -ErrorAction Stop
            return $true
        } catch {
            if (-not $script:OutWarned) {
                Write-Warning "Could not update $($script:OutPath) (is it open in Excel?). It will be updated after the next row; close it to see new results."
                $script:OutWarned = $true
            }
            return $false
        }
    }

    function Add-Row($Status, $Name, $From, $Expires, $ServerKey, $Issuing, $Root, $RootKey, $P256, $CtCas, $Notes) {
        $row = New-Object psobject
        $vals = @($Status, $Name, $From, $Expires, $ServerKey, $Issuing, $Root, $RootKey, $P256, $CtCas, $Notes)
        for ($i = 0; $i -lt $Columns.Count; $i++) {
            $v = $vals[$i]; if ($null -eq $v) { $v = '' }
            Add-Member -InputObject $row -MemberType NoteProperty -Name $Columns[$i] -Value ([string]$v)
        }
        $Rows.Add($row)
        if ($script:OutPath) { [void](Write-OutFile) }
    }

    function Get-CtCas([string] $Name) {
        # every CA seen for this name in the CT logs, in the order first seen, separated by "; "
        if (-not $script:ByName -or -not $script:ByName.ContainsKey($Name)) { return '' }
        $seen = @()
        foreach ($p in $script:ByName[$Name]) { if ($seen -cnotcontains $p.Ca) { $seen += $p.Ca } }
        return ($seen -join '; ')
    }

    function Get-CtByCa([string] $Name) {
        # one entry per CA with a certificate for this name: Ca, newest crt.sh Id
        $out = New-Object System.Collections.Generic.List[object]
        if (-not $script:ByName -or -not $script:ByName.ContainsKey($Name)) { return , $out }
        $order = @(); $newest = @{}
        foreach ($p in $script:ByName[$Name]) {
            if (-not $newest.ContainsKey($p.Ca)) { $order += $p.Ca; $newest[$p.Ca] = $p.Id }
            elseif ($p.Id -gt $newest[$p.Ca]) { $newest[$p.Ca] = $p.Id }
        }
        foreach ($c in $order) { $out.Add([pscustomobject]@{ Ca = $c; Id = $newest[$c] }) }
        return , $out
    }

    # ---- downloads (crt.sh and CA addresses) ----------------------------------------------
    function Get-Url([string] $Url, [int] $Seconds) {
        # the body as byte[]; throws on any failure (including HTTP errors)
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Timeout = $Seconds * 1000
        $req.ReadWriteTimeout = $Seconds * 1000
        $req.UserAgent = "Check-P256Chain/$ScriptVersion"
        $req.AllowAutoRedirect = $true
        $resp = $req.GetResponse()
        try {
            $ms = New-Object System.IO.MemoryStream
            $resp.GetResponseStream().CopyTo($ms)
            return , $ms.ToArray()
        } finally { $resp.Close() }
    }

    function Get-Download([string] $Url) {
        # 3 tries, results cached for the run (crt.sh is slow); $null if it cannot be downloaded
        if ($NoDownload -or -not $Url) { return $null }
        if ($DlCache.ContainsKey($Url)) {
            if ($DlCache[$Url] -is [byte[]]) { return , $DlCache[$Url] }
            return $null                      # already failed 3 times in this run
        }
        for ($try = 1; $try -le 3; $try++) {
            try {
                $data = Get-Url $Url $DownloadTimeoutSeconds
                if ($data -and $data.Length -gt 0) { $DlCache[$Url] = $data; return , $data }
            } catch { }
            if ($try -lt 3) { Start-Sleep -Seconds ($try * 10) }   # crt.sh limits how fast it may be called
        }
        $DlCache[$Url] = $false
        return $null
    }

    function ConvertTo-Cert($Data) {
        # first certificate in downloaded bytes: PEM, DER or PKCS#7; $null if none
        if (-not ($Data -is [byte[]]) -or $Data.Length -eq 0) { return $null }
        $text = [Text.Encoding]::ASCII.GetString($Data)
        $m = [regex]::Match($text, '-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----')
        try {
            if ($m.Success) {
                return (New-Object $X509 (, [Convert]::FromBase64String(($m.Groups[1].Value -replace '\s', ''))))
            }
            $col = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
            $col.Import($Data)
            if ($col.Count -gt 0) { return $col[0] }
        } catch { }
        try { return (New-Object $X509 (, $Data)) } catch { return $null }
    }

    function Get-CertFromUrl([string] $Url) { return (ConvertTo-Cert (Get-Download $Url)) }

    # ---- DER reading (signatures and extensions) -------------------------------------------
    function Read-Der([byte[]] $B, [int] $Pos) {
        $len = [int]$B[$Pos + 1]; $start = $Pos + 2
        if ($len -band 0x80) {
            $n = $len -band 0x7f; $len = 0
            for ($i = 0; $i -lt $n; $i++) { $len = $len * 256 + [int]$B[$Pos + 2 + $i] }
            $start = $Pos + 2 + $n
        }
        if ($start + $len -gt $B.Length) { throw 'bad DER' }
        return [pscustomobject]@{ Tag = [int]$B[$Pos]; Start = $start; Len = $len; End = $start + $len }
    }

    function Get-DerChildren([byte[]] $B, $Node) {
        $out = New-Object System.Collections.Generic.List[object]
        $p = $Node.Start
        while ($p -lt $Node.End) { $k = Read-Der $B $p; $out.Add($k); $p = $k.End }
        return , $out
    }

    function Get-DerOid([byte[]] $B, $Node) {
        $parts = New-Object System.Collections.Generic.List[long]
        [long]$v = 0
        for ($i = $Node.Start; $i -lt $Node.End; $i++) {
            $v = $v * 128 + ($B[$i] -band 0x7f)
            if (-not ($B[$i] -band 0x80)) { $parts.Add($v); $v = 0 }
        }
        if ($parts.Count -eq 0) { return '' }
        $first = 2; if ($parts[0] -lt 40) { $first = 0 } elseif ($parts[0] -lt 80) { $first = 1 }
        $all = @($first, ($parts[0] - 40 * $first)) + @($parts | Select-Object -Skip 1)
        return ($all -join '.')
    }

    function Get-IntLen([byte[]] $B, $Node) {
        # length of a DER INTEGER without its leading zero byte
        $n = $Node.Len; $p = $Node.Start
        while ($n -gt 1 -and $B[$p] -eq 0) { $n--; $p++ }
        return $n
    }

    function Get-Hex([byte[]] $B, [int] $Start, [int] $Len) {
        $sb = New-Object System.Text.StringBuilder
        for ($i = $Start; $i -lt $Start + $Len; $i++) { [void]$sb.Append($B[$i].ToString('X2')) }
        return $sb.ToString()
    }

    function Get-Extension($Cert, [string] $Oid) {
        foreach ($e in $Cert.Extensions) { if ($e.Oid.Value -eq $Oid) { return $e } }
        return $null
    }

    # ---- certificate helpers ---------------------------------------------------------------
    $Curves = @{
        '06082A8648CE3D030107' = 'P-256'   # prime256v1 / secp256r1
        '06052B81040022'       = 'P-384'   # secp384r1
        '06052B81040023'       = 'P-521'   # secp521r1
    }

    function Get-KeyType($Cert) {
        # P-256, P-384, RSA-2048, ... for the certificate's own key
        $oid = $Cert.PublicKey.Oid.Value
        if ($oid -eq '1.2.840.10045.2.1') {
            $hex = Get-Hex $Cert.PublicKey.EncodedParameters.RawData 0 $Cert.PublicKey.EncodedParameters.RawData.Length
            if ($Curves.ContainsKey($hex)) { return $Curves[$hex] }
            return "EC ($hex)"
        }
        if ($oid -eq '1.2.840.113549.1.1.1') {
            try {
                $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Cert)
                return "RSA-$($rsa.KeySize)"
            } catch { return 'RSA' }
        }
        return [string]$Cert.PublicKey.Oid.FriendlyName
    }

    function Get-SigKey($Cert) {
        # key type of the CA that SIGNED this certificate, read from the signature itself: ECDSA r
        # and s are at most 32 bytes for P-256, 48 for P-384, 66 for P-521; an RSA signature is as
        # long as the key. Works without the CA certificate. '' if it cannot tell.
        try {
            $alg = $Cert.SignatureAlgorithm.Value
            $b = $Cert.RawData
            $top = Get-DerChildren $b (Read-Der $b 0)
            $sig = $top[2]                                    # BIT STRING; first byte = unused bits
            if ($alg.StartsWith('1.2.840.10045.4.')) {
                $rs = Get-DerChildren $b (Read-Der $b ($sig.Start + 1))
                $m = [Math]::Max((Get-IntLen $b $rs[0]), (Get-IntLen $b $rs[1]))
                if ($m -le 32) { return 'P-256' }
                if ($m -le 48) { return 'P-384' }
                if ($m -le 66) { return 'P-521' }
                return ''
            }
            if ($alg.StartsWith('1.2.840.113549.1.1.')) { return "RSA-$(($sig.Len - 1) * 8)" }
        } catch { }
        return ''
    }

    function Get-AiaUrl($Cert) {
        # first "CA Issuers" URL in the Authority Information Access extension, or ''
        $e = Get-Extension $Cert '1.3.6.1.5.5.7.1.1'
        if (-not $e) { return '' }
        try {
            $b = $e.RawData
            foreach ($ad in (Get-DerChildren $b (Read-Der $b 0))) {
                $k = Get-DerChildren $b $ad
                if ((Get-DerOid $b $k[0]) -eq '1.3.6.1.5.5.7.48.2' -and $k[1].Tag -eq 0x86) {
                    return [Text.Encoding]::ASCII.GetString($b, $k[1].Start, $k[1].Len)
                }
            }
        } catch { }
        return ''
    }

    function Get-Aki($Cert) {
        $e = Get-Extension $Cert '2.5.29.35'
        if (-not $e) { return '' }
        try {
            $b = $e.RawData
            foreach ($k in (Get-DerChildren $b (Read-Der $b 0))) { if ($k.Tag -eq 0x80) { return (Get-Hex $b $k.Start $k.Len) } }
        } catch { }
        return ''
    }

    function Get-Ski($Cert) {
        $e = Get-Extension $Cert '2.5.29.14'
        if (-not $e) { return '' }
        try { $b = $e.RawData; $k = Read-Der $b 0; return (Get-Hex $b $k.Start $k.Len) } catch { return '' }
    }

    function Test-SelfIssued($Cert) { return ($Cert.Subject -ceq $Cert.Issuer) }

    function Get-IsoDate($Cert) {
        return $Cert.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    }

    # ---- the trust store ------------------------------------------------------------------
    $IndexBySki = @{}
    $IndexBySubject = @{}
    $OsIssuerCache = @{}
    $script:IndexLoaded = $false

    function Add-ToIndex($Cert) {
        $kt = Get-KeyType $Cert
        $ski = Get-Ski $Cert
        if ($ski -and -not $IndexBySki.ContainsKey($ski)) { $IndexBySki[$ski] = $kt }
        if (-not $IndexBySubject.ContainsKey($Cert.Subject)) { $IndexBySubject[$Cert.Subject] = $kt }
    }

    function Import-TrustStore {
        if ($TrustBundle) {
            $path = Resolve-UserPath $TrustBundle
            if (-not (Test-Path -LiteralPath $path)) { Say "warning: trust bundle $TrustBundle not found; roots are checked by download or by name only"; return }
            Say "Loading trust store $TrustBundle ..."
            $text = [IO.File]::ReadAllText($path)
            foreach ($m in [regex]::Matches($text, '-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----')) {
                try { Add-ToIndex (New-Object $X509 (, [Convert]::FromBase64String(($m.Groups[1].Value -replace '\s', '')))) } catch { }
            }
        } else {
            Say 'Loading trust store (this computer''s root certificate stores) ...'
            $names = @('Root'); if ($OnWindows) { $names += 'AuthRoot' }
            foreach ($loc in @('LocalMachine', 'CurrentUser')) {
                foreach ($n in $names) {
                    try {
                        $st = New-Object System.Security.Cryptography.X509Certificates.X509Store($n, $loc)
                        $st.Open('ReadOnly, OpenExistingOnly')
                        foreach ($c in $st.Certificates) { Add-ToIndex $c }
                        $st.Close()
                    } catch { }
                }
            }
        }
        $script:IndexLoaded = $true
        Say "  $($IndexBySubject.Count) root certificates loaded"
    }

    function Get-OsIssuerKeyType($Cert) {
        # Windows only: ask Windows to find the issuer of this certificate as a trusted root, as a
        # browser would (Windows fetches roots it does not have yet from Windows Update).
        $key = "$($Cert.Issuer)|$(Get-Aki $Cert)"
        if ($OsIssuerCache.ContainsKey($key)) { return $OsIssuerCache[$key] }
        $result = ''
        try {
            $ch = New-Object System.Security.Cryptography.X509Certificates.X509Chain
            $ch.ChainPolicy.RevocationMode = 'NoCheck'
            $ch.ChainPolicy.VerificationFlags = 'AllowUnknownCertificateAuthority, IgnoreNotTimeValid'
            $ch.ChainPolicy.UrlRetrievalTimeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
            [void]$ch.Build($Cert)
            $untrusted = $false
            foreach ($s in $ch.ChainStatus) { if ([string]$s.Status -match 'UntrustedRoot|PartialChain') { $untrusted = $true } }
            if (-not $untrusted -and $ch.ChainElements.Count -ge 2) {
                $issuer = $ch.ChainElements[1].Certificate
                if ((Test-SelfIssued $issuer) -and $issuer.Subject -ceq $Cert.Issuer) { $result = Get-KeyType $issuer }
            }
            $ch.Reset()
        } catch { }
        $OsIssuerCache[$key] = $result
        return $result
    }

    function Get-StoreKeyType($Cert) {
        # key type of this certificate's issuer if the issuer is a trusted root, else ''
        $aki = Get-Aki $Cert
        if ($aki -and $IndexBySki.ContainsKey($aki)) { return $IndexBySki[$aki] }
        if ($IndexBySubject.ContainsKey($Cert.Issuer)) { return $IndexBySubject[$Cert.Issuer] }
        if ($OnWindows -and -not $TrustBundle -and -not $NoDownload) { return (Get-OsIssuerKeyType $Cert) }
        return ''
    }

    function Get-RootKeyType($Top) {
        # the top certificate's issuer's key type: trust store, else download; '' if neither works
        $kt = Get-StoreKeyType $Top
        if ($kt) { return $kt }
        $url = Get-AiaUrl $Top
        if ($url) {
            $c = Get-CertFromUrl $url
            if ($c) { return (Get-KeyType $c) }
        }
        return ''
    }

    # ---- reading a server's chain ------------------------------------------------------------
    $script:Captured = $null
    $Callback = [System.Net.Security.RemoteCertificateValidationCallback] {
        param($snd, $certificate, $chain, $errs)
        try {
            $leafCert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $certificate.GetRawCertData())
            $others = New-Object System.Collections.Generic.List[object]
            if ($chain) {
                if ($script:IsCoreRuntime) {
                    # PowerShell 7: the certificates the server sent
                    foreach ($c in $chain.ChainPolicy.ExtraStore) {
                        $others.Add((New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $c.RawData)))
                    }
                } else {
                    # Windows PowerShell 5.1: only the chain Windows built is available
                    foreach ($e in $chain.ChainElements) {
                        $others.Add((New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $e.Certificate.RawData)))
                    }
                }
            }
            $script:Captured = [pscustomobject]@{ Leaf = $leafCert; Others = $others }
        } catch { }
        return $true   # read the chain even if it is not trusted
    }
    $script:IsCoreRuntime = $IsCore

    function Get-OrderedChain($Leaf, $Others) {
        # leaf first, then each issuer in turn; certificates that do not fit go before the top one
        $pool = New-Object System.Collections.Generic.List[object]
        foreach ($c in $Others) {
            if ($c.Thumbprint -eq $Leaf.Thumbprint) { continue }
            $dup = $false; foreach ($p in $pool) { if ($p.Thumbprint -eq $c.Thumbprint) { $dup = $true } }
            if (-not $dup) { $pool.Add($c) }
        }
        $linked = New-Object System.Collections.Generic.List[object]
        $linked.Add($Leaf); $cur = $Leaf
        while (-not (Test-SelfIssued $cur)) {
            $next = $null
            foreach ($c in $pool) { if ($c.Subject -ceq $cur.Issuer) { $next = $c; break } }
            if (-not $next) { break }
            [void]$pool.Remove($next); $linked.Add($next); $cur = $next
        }
        $out = New-Object System.Collections.Generic.List[object]
        if ($linked.Count -eq 1) {
            $out.Add($Leaf); foreach ($c in $pool) { $out.Add($c) }
        } else {
            for ($i = 0; $i -lt $linked.Count - 1; $i++) { $out.Add($linked[$i]) }
            foreach ($c in $pool) { $out.Add($c) }
            $out.Add($linked[$linked.Count - 1])
        }
        return , $out
    }

    function Get-ServerChain([string] $HostName, [int] $Port) {
        # the server's certificates, leaf first; an empty list if it cannot be reached in time
        $protocols = [System.Security.Authentication.SslProtocols]::Tls12
        try { $protocols = $protocols -bor [System.Security.Authentication.SslProtocols]'Tls13' } catch { }
        foreach ($p in (@($protocols, [System.Security.Authentication.SslProtocols]::Tls12) | Select-Object -Unique)) {
            $script:Captured = $null
            $tcp = New-Object System.Net.Sockets.TcpClient
            try {
                $connect = $tcp.BeginConnect($HostName, $Port, $null, $null)
                if (-not $connect.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)) { throw 'timeout' }
                $tcp.EndConnect($connect)
                $tcp.ReceiveTimeout = $TimeoutSeconds * 1000
                $tcp.SendTimeout = $TimeoutSeconds * 1000
                $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $Callback)
                try { $ssl.AuthenticateAsClient($HostName, $null, $p, $false) } catch { } finally { $ssl.Dispose() }
            } catch {
                $script:Captured = $null
                if ($_.Exception.Message -match 'timeout') { break }   # no point retrying a silent host
            } finally { $tcp.Close() }
            if ($script:Captured) {
                return , (Get-OrderedChain $script:Captured.Leaf $script:Captured.Others)
            }
        }
        return , (New-Object System.Collections.Generic.List[object])
    }

    # ---- evaluate a chain ------------------------------------------------------------------
    $Reissue = 'Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA).'

    function Join-Note([string] $Notes, [string] $More) {
        if ($Notes) { return "$Notes $More" }
        return $More
    }

    function Invoke-Evaluate([string] $Name, [string] $From, [string] $Notes, $Certs) {
        $leaf = $Certs[0]; $top = $Certs[$Certs.Count - 1]
        $issuer = Get-CALabel $leaf.Issuer
        $status = 'OK'; $p256 = ''
        $rootName = ''; $rootKey = ''

        # 1. CA certificates in the chain (sent by the server, or downloaded)
        for ($i = 1; $i -lt $Certs.Count; $i++) {
            if ((Get-KeyType $Certs[$i]) -eq 'P-256') {
                $status = 'FIX NEEDED'
                $l = Get-CALabel $Certs[$i].Subject
                if ($p256) { $p256 = "$p256; $l" } else { $p256 = $l }
            }
        }

        # 2. The issuing CA's key, read from the server certificate's own signature. This needs no
        #    other certificate, so it also works when the CA certificate was not sent or downloaded.
        $ikey = Get-SigKey $leaf
        if ($ikey -eq 'P-256' -and $status -ne 'FIX NEEDED') {
            $status = 'FIX NEEDED'; $p256 = "$issuer (issuing CA; P-256 signature)"
        }

        # 3. The root
        if ($Certs.Count -eq 1 -and -not (Test-SelfIssued $leaf)) {
            # only the server certificate is available. If its issuer is in the trust store, it is the root.
            $rootKey = Get-StoreKeyType $leaf
            if ($rootKey) {
                $rootName = Get-CALabel $leaf.Issuer
                if ($rootKey.StartsWith('P-256') -and $status -ne 'FIX NEEDED') { $status = 'FIX NEEDED'; $p256 = "$rootName (root)" }
            } else {
                $rootName = 'not checked'
            }
            if (-not $rootKey -and $status -ne 'FIX NEEDED') {
                $status = 'CHECK BY HAND'
                $k = $ikey; if (-not $k) { $k = 'unknown' }
                $Notes = Join-Note $Notes "Issuing CA key is $k (read from the certificate signature), but its CA certificate could not be downloaded, so the root was not checked: check the root against advisory section 4."
            }
        } else {
            if ((Test-SelfIssued $top) -and $Certs.Count -gt 1) {
                $rootName = $top.Subject; $rootKey = Get-KeyType $top
            } else {
                $rootName = $top.Issuer
                $rootKey = Get-RootKeyType $top
                # not in the trust store and not downloadable: read the root's key from the signature on
                # the top CA certificate, which the root made
                if (-not $rootKey) { $rootKey = Get-SigKey $top; if ($rootKey) { $rootKey = "$rootKey (from signature)" } }
                if ($rootKey.StartsWith('P-256')) {
                    $status = 'FIX NEEDED'
                    $l = "$(Get-CALabel $rootName) (root)"
                    if ($p256) { $p256 = "$p256; $l" } else { $p256 = $l }
                }
                if (-not $rootKey) { $rootKey = 'not found' }
            }
            $rootName = Get-CALabel $rootName
        }

        # 4. Fallback: known P-256 root names (the name may be in CN or OU)
        $m = [regex]::Match($top.Issuer, $RootPattern)
        if ($m.Success -and $status -ne 'FIX NEEDED') { $status = 'FIX NEEDED'; $p256 = "$($m.Groups[1].Value) (root, known by name)" }
        if ($rootKey -eq 'not found' -and $status -eq 'OK') {
            $status = 'CHECK BY HAND'
            $Notes = Join-Note $Notes "Root CA not in this computer's trust store and could not be downloaded: check it against advisory section 4."
        }
        if ($status -eq 'FIX NEEDED') { $Notes = "$Reissue $Notes" }
        if ($Notes.EndsWith(' ')) { $Notes = $Notes.Substring(0, $Notes.Length - 1) }

        $plain = ($Name -split ':')[0]
        Add-Row $status $Name $From (Get-IsoDate $leaf) (Get-KeyType $leaf) $issuer $rootName $rootKey $p256 (Get-CtCas $plain) $Notes
    }

    function Add-NotDownloaded([string] $Name, [string] $From, [string] $Ca, $Id, [string] $Extra) {
        # The certificate could not be downloaded from crt.sh, but the CT search gave its issuing CA's name.
        $cn = $Ca; $i = $Ca.LastIndexOf(' ('); if ($i -ge 0) { $cn = $Ca.Substring(0, $i) }
        $plain = ($Name -split ':')[0]
        if ($P256CAs -ccontains $cn) {
            Add-Row 'FIX NEEDED' $Name $From '' '' $Ca '' '' "$cn (known P-256 issuing CA, by name)" (Get-CtCas $plain) `
                "$Reissue Certificate (crt.sh id $Id) could not be downloaded, so this is from the CA's name. $Extra"
        } else {
            Add-Row 'CHECK BY HAND' $Name $From '' '' $Ca '' '' '' (Get-CtCas $plain) `
                "Could not download this certificate (crt.sh id $Id) from crt.sh after 3 tries: re-run later, or check this CA against advisory section 4. $Extra"
        }
    }

    function Get-CtCopy($Id) {
        # that certificate from crt.sh and, if it can be downloaded, its issuing CA; $null if the
        # certificate itself cannot be downloaded
        if (-not $Id) { return $null }
        $leaf = Get-CertFromUrl "https://crt.sh/?d=$Id"
        if (-not $leaf) { return $null }
        $out = New-Object System.Collections.Generic.List[object]
        $out.Add($leaf)
        $url = Get-AiaUrl $leaf
        if ($url) { $ca = Get-CertFromUrl $url; if ($ca) { $out.Add($ca) } }
        return , $out
    }

    # ---- Certificate Transparency (crt.sh) --------------------------------------------------
    $ReIssuer = [regex]'"issuer_name"[ \t]*:[ \t]*"((?:[^"\\]|\\.)*)"'
    $ReNames = [regex]'"name_value"[ \t]*:[ \t]*"((?:[^"\\]|\\.)*)"'
    $ReId = [regex]'"id"[ \t]*:[ \t]*([0-9]+)'

    function Get-CtPairs([string] $Json) {
        # crt.sh JSON -> Ca, Name, Id for each name on each certificate. Each certificate is one JSON
        # object; splitting on "{" isolates them, so a reformatted or browser-saved file parses the same.
        $out = New-Object System.Collections.Generic.List[object]
        foreach ($obj in $Json.Split('{')) {
            $nv = $ReNames.Match($obj)
            if (-not $nv.Success -or $nv.Groups[1].Value -eq '') { continue }
            $iss = $ReIssuer.Match($obj)
            $issuerDn = ''; if ($iss.Success) { $issuerDn = $iss.Groups[1].Value.Replace('\"', '"') }
            $idm = $ReId.Match($obj)
            [long]$id = 0; if ($idm.Success) { $id = [long]$idm.Groups[1].Value }
            $ca = Get-CALabel $issuerDn
            foreach ($n in $nv.Groups[1].Value.Replace('\"', '"').Split(@('\n'), [StringSplitOptions]::None)) {
                $out.Add([pscustomobject]@{ Ca = $ca; Name = $n.ToLowerInvariant(); Id = $id })
            }
        }
        return , $out
    }

    function Get-CtJson([string] $Query) {
        # crt.sh is often slow or busy for large domains: retry, and succeed only when the reply is a
        # complete JSON array. $null on failure (never "no certificates").
        $url = "https://crt.sh/?q=$Query&output=json&exclude=expired&deduplicate=Y"
        for ($try = 1; $try -le 3; $try++) {
            try {
                $text = [Text.Encoding]::UTF8.GetString((Get-Url $url $CtTimeoutSeconds)).Trim()
                if ($text.StartsWith('[') -and $text.EndsWith(']')) { return $text }
            } catch { }
            if ($try -lt 3) {
                Say "    crt.sh did not answer completely (try $try of 3); waiting $($try * $CtRetryWait)s..."
                Start-Sleep -Seconds ($try * $CtRetryWait)
            }
        }
        return $null
    }

    function Add-CtNames($Pairs, [string] $D, [string] $Label) {
        # keep names that are D or end in .D (all names if D is empty); unique, sorted as `sort -u`
        $set = New-Object 'System.Collections.Generic.SortedSet[string]' ([StringComparer]::Ordinal)
        foreach ($p in $Pairs) {
            if ($p.Name.Length -eq 0) { continue }
            if ($D -and -not ($p.Name -ceq $D -or $p.Name.EndsWith(".$D", [StringComparison]::Ordinal))) { continue }
            [void]$set.Add("$($p.Ca)`t$($p.Name)`t$($p.Id)")
        }
        $hosts = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $wild = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $cas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $ids = New-Object 'System.Collections.Generic.HashSet[long]'
        $wOrder = New-Object System.Collections.Generic.List[string]; $wNewest = @{}
        foreach ($line in $set) {
            $f = $line.Split("`t")
            $pair = [pscustomobject]@{ Ca = $f[0]; Name = $f[1]; Id = [long]$f[2] }
            $AllPairs.Add($pair)
            [void]$cas.Add($pair.Ca); [void]$ids.Add($pair.Id)
            if (-not $pair.Name.StartsWith('*') -and $pair.Name -cmatch '^[a-z0-9._-]+$') {
                [void]$TargetSet.Add($pair.Name); [void]$hosts.Add($pair.Name)
            }
            if ($pair.Name.StartsWith('*.')) {
                # wildcard names: one entry per (name, issuing CA), with that CA's newest certificate id
                [void]$wild.Add($pair.Name)
                $k = "$($pair.Name)`t$($pair.Ca)"
                if (-not $wNewest.ContainsKey($k)) { $wOrder.Add($k); $wNewest[$k] = $pair.Id }
                elseif ($pair.Id -gt $wNewest[$k]) { $wNewest[$k] = $pair.Id }
            }
        }
        foreach ($k in $wOrder) {
            $f = $k.Split("`t")
            $Wildcards.Add([pscustomobject]@{ Name = $f[0]; Ca = $f[1]; Id = $wNewest[$k] })
        }
        Say "  ${Label}: $($ids.Count) unexpired certificates, $($hosts.Count) hostnames, $($wild.Count) wildcard names, from $($cas.Count) CAs"
    }

    function Add-Domain([string] $Name) {
        $d = $Name.Trim().ToLowerInvariant()
        if ($d.StartsWith('*.')) { $d = $d.Substring(2) }
        if ($d.StartsWith('.')) { $d = $d.Substring(1) }
        if ($d.EndsWith('.')) { $d = $d.Substring(0, $d.Length - 1) }
        if (-not $d) { return }
        Say "Looking up unexpired certificates for $d in Certificate Transparency logs (crt.sh)..."
        $pairs = New-Object System.Collections.Generic.List[object]
        $ok = $true
        Say "  subdomains (%.$d)..."
        $json = Get-CtJson "%25.$d"
        if ($null -ne $json) { foreach ($p in (Get-CtPairs $json)) { $pairs.Add($p) } }
        else { $ok = $false; $CtFailed.Add("*.$d") }
        Say "  bare domain ($d)..."
        $json = Get-CtJson $d
        if ($null -ne $json) { foreach ($p in (Get-CtPairs $json)) { $pairs.Add($p) } }
        else { $ok = $false; $CtFailed.Add($d) }
        if (-not $ok) {
            Write-Warning "crt.sh lookup failed for part of $d, so its results are INCOMPLETE (see the NOT CHECKED row). Try again later, or save the JSON from your browser and use -CtJson."
        }
        Add-CtNames $pairs $d $d
    }

    function Add-CtJsonFile([string] $File) {
        $path = Resolve-UserPath $File
        if (-not (Test-Path -LiteralPath $path)) { throw "cannot read $File" }
        $text = [IO.File]::ReadAllText($path).Trim()
        if (-not $text.StartsWith('[')) { throw "$File is not crt.sh JSON (open the crt.sh URL with &output=json and save the page)" }
        Add-CtNames (Get-CtPairs $text) '' $File
    }

    $PipedTargets = New-Object System.Collections.Generic.List[string]
}

process {
    foreach ($t in $Target) {
        if (-not [string]::IsNullOrWhiteSpace($t)) { $PipedTargets.Add($t.Trim().ToLowerInvariant()) }
    }
}

end {
    if ($PipedTargets.Count -eq 0 -and -not $Domain -and -not $DomainsFile -and -not $CtJson) {
        Write-Host 'Usage:'
        Write-Host '  .\Check-P256Chain.ps1 -Domain example.com -OutFile p256-results.csv'
        Write-Host '  .\Check-P256Chain.ps1 -DomainsFile domains.txt -OutFile p256-results.csv'
        Write-Host '  .\Check-P256Chain.ps1 host[:port] [host[:port] ...] -OutFile p256-results.csv'
        Write-Host '  .\Check-P256Chain.ps1 -CtJson saved.json -OutFile p256-results.csv'
        Write-Host 'Full help: Get-Help .\Check-P256Chain.ps1 -Full'
        exit 2
    }

    # ---- the domains, then the hostnames ----
    try {
        foreach ($d in @($Domain)) { if ($d) { Add-Domain $d } }
        if ($DomainsFile) {
            $path = Resolve-UserPath $DomainsFile
            if (-not (Test-Path -LiteralPath $path)) { throw "cannot read domains file '$DomainsFile'" }
            foreach ($line in [IO.File]::ReadAllLines($path)) {
                $line = ($line -replace '#.*', '').Trim()
                if (-not $line) { continue }
                Add-Domain $line; Start-Sleep -Seconds 2   # be gentle with crt.sh
            }
        }
        foreach ($f in @($CtJson)) { if ($f) { Add-CtJsonFile $f } }
    } catch {
        Write-Error "error: $($_.Exception.Message)"
        exit 2
    }
    foreach ($t in $PipedTargets) { [void]$TargetSet.Add($t) }

    # names seen in the CT logs, for the ct_log_cas column and the CT log copies
    $script:ByName = @{}
    foreach ($p in $AllPairs) {
        if (-not $script:ByName.ContainsKey($p.Name)) { $script:ByName[$p.Name] = New-Object System.Collections.Generic.List[object] }
        $script:ByName[$p.Name].Add($p)
    }

    $script:OutPath = ''
    if ($OutFile) {
        $script:OutPath = Resolve-UserPath $OutFile
        try { [IO.File]::WriteAllText($script:OutPath, "$Header`n", (New-Object System.Text.UTF8Encoding($false))) }
        catch { Write-Error "error: cannot write $OutFile"; exit 2 }
        Say "Writing results to $OutFile (updated after every row)"
    }

    $targets = New-Object System.Collections.Generic.List[string]
    foreach ($t in $TargetSet) { $targets.Add($t) }
    $targets.Sort([StringComparer]::Ordinal)
    $total = $targets.Count; $nwild = $Wildcards.Count
    if ($total -gt 0 -or $nwild -gt 0) { Import-TrustStore }

    # ---- failed CT lookups ----
    foreach ($qn in $CtFailed) {
        Add-Row 'NOT CHECKED' $qn 'crt.sh lookup failed' '' '' '' '' '' '' '' `
            "crt.sh did not answer after 3 tries, so certificates for $qn are MISSING from these results. Re-run later, or save the crt.sh JSON from a browser and use -CtJson."
    }

    # ---- wildcard certificates ----
    # A wildcard name has no host to connect to, so check the newest certificate each CA issued for
    # it, from the CT log copy, with its issuing CA downloaded from the certificate.
    $wcount = 0
    foreach ($w in $Wildcards) {
        $wcount++
        Say "[wildcard $wcount/$nwild] $($w.Name) ($($w.Ca))"
        $certs = Get-CtCopy $w.Id
        if ($certs) {
            Invoke-Evaluate $w.Name 'CT log copy (wildcard)' "Find the servers that use this wildcard certificate (crt.sh id $($w.Id))." $certs
        } else {
            Add-NotDownloaded $w.Name 'CT log copy (wildcard)' $w.Ca $w.Id 'Find the servers that use this wildcard certificate.'
        }
    }

    # ---- check each host ----
    $count = 0
    foreach ($t in $targets) {
        $count++
        $hostName = $t; $port = 443
        if ($t -match '^([^:]+):([0-9]+)$') { $hostName = $Matches[1]; $port = [int]$Matches[2] }
        Say "[$count/$total] ${hostName}:$port"
        $certs = Get-ServerChain $hostName $port
        # a server that sends only its own certificate: download its issuing CA, as browsers do
        if ($certs.Count -eq 1 -and -not (Test-SelfIssued $certs[0]) -and -not (Get-StoreKeyType $certs[0])) {
            $url = Get-AiaUrl $certs[0]
            if ($url) { $ca = Get-CertFromUrl $url; if ($ca) { $certs.Add($ca) } }
        }
        $label = $hostName; if ($port -ne 443) { $label = "${hostName}:$port" }
        $cas = Get-CtByCa $hostName
        $served = ''
        if ($certs.Count -gt 0) {
            $served = Get-CALabel $certs[0].Issuer
            Invoke-Evaluate $label 'live server' '' $certs
            $from = 'CT log copy (another CA for this name)'
            $why = 'This name also has a certificate from this CA in the CT logs; it is not the one this server sent. It may be on another server, region or CDN, or unused: find where it is deployed.'
        } elseif ($cas.Count -gt 0) {
            $from = 'CT log copy (server not reachable)'
            $why = 'Server not reachable from here (internal, firewalled or retired?). Checked the newest certificate from this CA in the CT logs: confirm where it is deployed.'
        } else {
            Add-Row 'NOT CHECKED' $label 'server not reachable' '' '' '' '' '' '' '' `
                "Could not connect within ${TimeoutSeconds}s or no certificate returned. Check the name and port, or run from a network that reaches it."
            continue
        }
        # One more row for each CA in the CT logs that is not the CA of the certificate the server sent.
        foreach ($c in $cas) {
            if (-not $c.Ca -or $c.Ca -ceq $served) { continue }
            $ct = Get-CtCopy $c.Id
            if ($ct) { Invoke-Evaluate $label $from "$why (crt.sh id $($c.Id))" $ct }
            else { Add-NotDownloaded $label $from $c.Ca $c.Id $why }
        }
    }

    # ---- results: worst first, then a summary on screen ----
    if ($script:OutPath -and -not (Write-OutFile)) {
        $alt = [IO.Path]::ChangeExtension($script:OutPath, $null) + '-' + (Get-Date -Format 'HHmmss') + '.csv'
        $script:OutPath = $alt
        if (Write-OutFile) { Write-Warning "Results written to $alt instead." }
    }
    $where = ''; if ($script:OutPath) { $where = " in $($script:OutPath)" }
    Say ''
    Say "Done: $count hosts and $wcount wildcard names, $($Rows.Count) rows$where."
    foreach ($s in @('FIX NEEDED', 'CHECK BY HAND', 'NOT CHECKED', 'OK')) {
        $n = @($Rows | Where-Object { $_.status -eq $s }).Count
        Say ('  {0,-14} {1}' -f $s, $n)
    }
    if (-not $script:OutPath -or $PassThru) { Get-SortedRows | ForEach-Object { $_ } }
}
