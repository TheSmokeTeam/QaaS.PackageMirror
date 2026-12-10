using System.Security.Cryptography;
using System.Text.Json;
using QaaS.PackageMirror.Tools.Infrastructure;
using Xunit;

namespace QaaS.PackageMirror.Tests;

public sealed class BetaSnapshotTests
{
    [Fact]
    public void PinnedProducerOverridesHigherStableAndSameVersionDependencyCopies()
    {
        var temp = Directory.CreateTempSubdirectory();
        try
        {
            const string id = "qaas.runner";
            const string version = "4.11.0-beta.1";
            var pins = Path.Combine(temp.FullName, "pins");
            var combined = Path.Combine(temp.FullName, "packages", "qaas");
            var package = Path.Combine(Directory.CreateDirectory(Path.Combine(pins, "QaaS.Runner", id, version)).FullName, "runner.nupkg");
            File.WriteAllText(package, "authoritative producer bytes");
            var hash = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(package)));
            var source = new BetaSource("TheSmokeTeam/QaaS.Runner", version, new string('a', 40), "42", new() { [id] = hash });
            var snapshot = new BetaSnapshot([source]);
            foreach (var other in new[] { "4.11.0", version })
            {
                var dir = Directory.CreateDirectory(Path.Combine(combined, id, other));
                File.WriteAllText(Path.Combine(dir.FullName, "runner.nupkg"), "dependency bytes");
            }
            snapshot.ApplyProducerPackages(pins, combined);
            snapshot.VerifyOutput(temp.FullName);
            var result = Path.Combine(combined, id, version, "runner.nupkg");
            Assert.Equal("authoritative producer bytes", File.ReadAllText(result));
            File.AppendAllText(result, "changed");
            Assert.Throws<InvalidDataException>(() => snapshot.VerifyOutput(temp.FullName));
            File.AppendAllText(package, "changed");
            Assert.Throws<InvalidDataException>(() => snapshot.ApplyProducerPackages(pins, combined));
        }
        finally { temp.Delete(true); }
    }

    [Fact]
    public void DocsPinAndVerifiedAssetsMustBeProvidedTogether()
    {
        var first = new BetaSnapshot([]);
        first.VerifyDocs(null);
        Assert.Throws<InvalidDataException>(() => first.VerifyDocs("unrelated-stable-docs"));
        var final = new BetaSnapshot([], new BetaDocs("TheSmokeTeam/qaas-docs", "2.7.0-beta.1", new string('b',40), "31", new()));
        Assert.Throws<InvalidDataException>(() => final.VerifyDocs(null));
        Assert.Throws<InvalidDataException>(() => final.VerifyDocs("undownloaded-docs"));
    }

    [Fact]
    public void UntrustedManifestPackageNamesCannotEscapeTheStagingDirectory()
    {
        var path = Path.GetTempFileName();
        try
        {
            var sources = new[] { "Framework", "Runner" }.Select(repo =>
                new BetaSource("TheSmokeTeam/QaaS."+repo, "1.0.0-beta.1", new string('b', 40), "2",
                    new() { ["../outside"] = new string('c', 64) })).ToArray();
            File.WriteAllText(path, JsonSerializer.Serialize(new BetaSnapshot(sources)));
            Assert.Throws<InvalidDataException>(() => BetaSnapshot.Read(path));
        }
        finally { File.Delete(path); }
    }
}
