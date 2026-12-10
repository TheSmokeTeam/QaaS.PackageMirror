using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace QaaS.PackageMirror.Tools.Infrastructure;

/// <summary>Exact producer artifacts selected for a prerelease snapshot.</summary>
internal sealed record BetaSource(string Repository, string Tag, string Commit, string RunId, Dictionary<string, string> Packages);

internal sealed record BetaDocs(string Repository, string Tag, string Commit, string RunId, Dictionary<string, string> Assets);

internal sealed record BetaSnapshot(BetaSource[] Sources, BetaDocs? Docs = null)
{
    internal static BetaSnapshot Read(string path)
    {
        var snapshot = JsonSerializer.Deserialize<BetaSnapshot>(File.ReadAllText(path),
            new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
        if (snapshot?.Sources is not { Length: 2 } ||
            !snapshot.Sources.Select(s => s.Repository).Order().SequenceEqual(
                new[] { "TheSmokeTeam/QaaS.Framework", "TheSmokeTeam/QaaS.Runner" }))
            throw new InvalidDataException("A beta snapshot requires exact Framework and Runner pins.");
        foreach (var source in snapshot.Sources)
        {
            var ids = source.Repository.EndsWith("Framework", StringComparison.Ordinal)
                ? new[] { "qaas.framework.configurations", "qaas.framework.executions", "qaas.framework.infrastructure",
                    "qaas.framework.policies", "qaas.framework.protocols", "qaas.framework.providers",
                    "qaas.framework.sdk", "qaas.framework.serialization" }
                : new[] { "qaas.runner", "qaas.runner.assertions", "qaas.runner.infrastructure",
                    "qaas.runner.sessions", "qaas.runner.storage" };
            if (!Regex.IsMatch(source.Tag, @"\A[0-9]+\.[0-9]+\.[0-9]+-beta\.[1-9][0-9]*\z") ||
                !Regex.IsMatch(source.Commit, @"\A[0-9a-f]{40}\z") ||
                !Regex.IsMatch(source.RunId, @"\A[1-9][0-9]*\z") ||
                !source.Packages.Keys.Order().SequenceEqual(ids.Order()) ||
                source.Packages.Values.Any(hash => !Regex.IsMatch(hash, @"\A[0-9a-fA-F]{64}\z")))
                throw new InvalidDataException($"Invalid producer pin or package set for {source.Repository}.");
        }
        return snapshot;
    }

    // Other producers can restore older versions, or repository-signed copies of these same IDs.
    // Keep the selected producer's own package bytes authoritative before latest-version retention.
    internal void ApplyProducerPackages(string pinsRoot, string combinedRoot)
    {
        foreach (var source in Sources)
        foreach (var (id, digest) in source.Packages)
        {
            var packageRoot = Path.Combine(combinedRoot, id);
            var selectedRoot = Path.Combine(pinsRoot, source.Repository.Split('/')[1], id, source.Tag);
            var package = Directory.GetFiles(selectedRoot, "*.nupkg").Single();
            VerifyDigest(package, digest);
            if (Directory.Exists(packageRoot)) Directory.Delete(packageRoot, true);
            var destination = Directory.CreateDirectory(Path.Combine(packageRoot, source.Tag));
            File.Copy(package, Path.Combine(destination.FullName, Path.GetFileName(package)));
        }
    }

    internal void VerifyOutput(string mirrorRoot)
    {
        foreach (var source in Sources)
        foreach (var (id, digest) in source.Packages)
        {
            var root = Path.Combine(mirrorRoot, "packages", "qaas", id);
            var version = Directory.GetDirectories(root).Single();
            if (Path.GetFileName(version) != source.Tag)
                throw new InvalidDataException($"Incorrect retained version for {id}.");
            VerifyDigest(Directory.GetFiles(version, "*.nupkg").Single(), digest);
        }
    }

    internal void VerifyDocs(string? root)
    {
        if ((Docs is null) != (root is null))
            throw new InvalidDataException("Only the final beta snapshot includes the pinned documentation.");
        if (Docs is null) return;
        if (Docs.Repository != "TheSmokeTeam/qaas-docs" ||
            !Regex.IsMatch(Docs.Tag, @"\A[0-9]+\.[0-9]+\.[0-9]+-beta\.[1-9][0-9]*\z") ||
            !Regex.IsMatch(Docs.Commit, @"\A[0-9a-f]{40}\z") || !Regex.IsMatch(Docs.RunId, @"\A[1-9][0-9]*\z"))
            throw new InvalidDataException("Invalid docs build pin.");
        foreach (var name in new[] { DocsZimContract.ZimAssetFileName, DocsZimContract.ImageArchiveFileName, DocsZimContract.ProvenanceFileName })
        {
            if (!Docs.Assets.TryGetValue(name, out var hash) || !Regex.IsMatch(hash, @"\Asha256:[0-9a-f]{64}\z"))
                throw new InvalidDataException($"Missing tagged docs asset digest: {name}.");
            VerifyDigest(Path.Combine(root!, name), hash[7..]);
        }
        DocsZimContract.ReadAndValidate(Path.Combine(root!, DocsZimContract.ProvenanceFileName));
    }

    private static void VerifyDigest(string file, string expected)
    {
        using var stream = File.OpenRead(file);
        if (!Convert.ToHexString(SHA256.HashData(stream)).Equals(expected, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"Pinned producer package digest differs for {Path.GetFileName(file)}.");
    }
}
