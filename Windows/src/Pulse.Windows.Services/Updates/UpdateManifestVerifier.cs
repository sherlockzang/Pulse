using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Pulse.Windows.Services.Updates;

public sealed record SignedUpdateAsset(
    [property: JsonPropertyName("fileName")] string FileName,
    [property: JsonPropertyName("sha256")] string Sha256,
    [property: JsonPropertyName("sizeBytes")] long SizeBytes);

public sealed record SignedUpdateManifest(
    [property: JsonPropertyName("schemaVersion")] int SchemaVersion,
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("buildNumber")] int BuildNumber,
    [property: JsonPropertyName("channel")] string Channel,
    [property: JsonPropertyName("publishedAt")] DateTimeOffset PublishedAt,
    [property: JsonPropertyName("releaseNotes")] string ReleaseNotes,
    [property: JsonPropertyName("assets")] IReadOnlyList<SignedUpdateAsset> Assets);

/// <summary>
/// Cross-platform ECDSA P-256 detached-signature and SHA-256 package verifier.
/// Rejects ANY missing, invalid, or tampered update manifest or installer/nupkg payload.
/// Private signing keys NEVER exist inside source control.
/// </summary>
public static class UpdateManifestVerifier
{
    public sealed record VerificationResult(bool IsValid, string Reason, SignedUpdateManifest? Manifest = null);

    public static VerificationResult VerifyManifestSignature(
        byte[] manifestJsonBytes,
        string signatureBase64,
        string publicKeyPem)
    {
        if (string.IsNullOrWhiteSpace(publicKeyPem))
            return new VerificationResult(false, "未配置更新签名公钥（publicKeyPem 为空），已拒绝未经授权的更新。");
        if (string.IsNullOrWhiteSpace(signatureBase64))
            return new VerificationResult(false, "缺少更新清单数字签名（.sig），已拒绝更新。");

        byte[] sigBytes;
        try { sigBytes = Convert.FromBase64String(signatureBase64.Trim()); }
        catch { return new VerificationResult(false, "数字签名 Base64 格式无效。"); }

        try
        {
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportFromPem(publicKeyPem);
            var ok = ecdsa.VerifyData(manifestJsonBytes, sigBytes, HashAlgorithmName.SHA256);
            if (!ok)
                return new VerificationResult(false, "ECDSA P-256 数字签名校验失败，清单可能已被篡改或来源不受信任。");

            var manifest = JsonSerializer.Deserialize<SignedUpdateManifest>(manifestJsonBytes);
            if (manifest is null || manifest.SchemaVersion != 1 || string.IsNullOrWhiteSpace(manifest.Version))
                return new VerificationResult(false, "更新清单结构无效。");

            return new VerificationResult(true, "数字签名验证通过", manifest);
        }
        catch (Exception ex)
        {
            return new VerificationResult(false, $"签名校验异常：{ex.Message}");
        }
    }

    public static bool VerifyFileSha256(string filePath, string expectedSha256Hex)
    {
        if (!File.Exists(filePath) || string.IsNullOrWhiteSpace(expectedSha256Hex)) return false;
        using var fs = File.OpenRead(filePath);
        var hash = SHA256.HashData(fs);
        var actualHex = Convert.ToHexString(hash);
        return CryptographicOperations.FixedTimeEquals(
            Encoding.ASCII.GetBytes(actualHex.ToUpperInvariant()),
            Encoding.ASCII.GetBytes(expectedSha256Hex.Trim().ToUpperInvariant()));
    }

    public static string ComputePublicKeyFingerprint(string publicKeyPem)
    {
        if (string.IsNullOrWhiteSpace(publicKeyPem)) return "未配置";
        try
        {
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportFromPem(publicKeyPem);
            var spki = ecdsa.ExportSubjectPublicKeyInfo();
            var hash = SHA256.HashData(spki);
            return Convert.ToHexString(hash.AsSpan(0, 8));
        }
        catch { return "无效公钥"; }
    }

    /// <summary>Helper used by CI / release tooling to sign a manifest with an external PEM private key.</summary>
    public static string SignManifestBytes(byte[] manifestJsonBytes, string privateKeyPem)
    {
        using var ecdsa = ECDsa.Create();
        ecdsa.ImportFromPem(privateKeyPem);
        var sig = ecdsa.SignData(manifestJsonBytes, HashAlgorithmName.SHA256);
        return Convert.ToBase64String(sig);
    }
}
