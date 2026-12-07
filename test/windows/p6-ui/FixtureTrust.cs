using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

namespace Ion.Platform;

// Copied only into the disposable P6 acceptance build. It installs no root
// certificate in Windows and cannot authenticate a different TLS host.
static class FixtureTrust
{
    internal static SocketsHttpHandler WithFixtureAnchor(this SocketsHttpHandler handler)
    {
        var file = Environment.GetEnvironmentVariable("ION_P6_FIXTURE_CA");
        var host = Environment.GetEnvironmentVariable("ION_P6_FIXTURE_HOST");
        if (file is null || host is null) return handler;
        var certBytes = File.ReadAllBytes(file);
        handler.UseProxy = false;
        handler.SslOptions.RemoteCertificateValidationCallback = (sender, certificate, _, errors) =>
        {
            if (sender is not System.Net.Security.SslStream stream || stream.TargetHostName != host ||
                certificate is null || (errors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0)
                return false;
            using var anchor = X509CertificateLoader.LoadCertificate(certBytes);
            using var leaf = new X509Certificate2(certificate);
            using var chain = new X509Chain();
            chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
            chain.ChainPolicy.CustomTrustStore.Add(anchor);
            chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
            return chain.Build(leaf);
        };
        return handler;
    }
}
