// Dump: reads the local WoW Forever install.
//   Dump db2 <Table> <out.csv>        -> table as CSV (via DBCD + WoWDBDefs)
//   Dump fdid <outdir> <id> [id...]   -> raw files by FileDataID
//   Dump fdidlist <outdir> <list.txt> -> raw files, one FileDataID per line
using System.Globalization;
using System.Text;
using DBCD;
using DBCD.Providers;
using TACTSharp;

const string WowDir = @"C:\Program Files (x86)\World of Warcraft";
const string Product = "wowf";
string defsDir = Path.Combine(AppContext.BaseDirectory, @"..\..\..\..\deps\WoWDBDefs\definitions");
string listfile = Path.Combine(AppContext.BaseDirectory, @"..\..\..\..\listfile.csv");

// TACTSharp caches downloads under the working directory: keep one cache in the tool folder.
int[] pathArgs = args[0] switch { "db2" => [2], "fdid" => [1], "fdidlist" => [1, 2], _ => [] };
foreach (int i in pathArgs) args[i] = Path.GetFullPath(args[i]);
Directory.SetCurrentDirectory(Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, @"..\..\..\..")));

var build = new BuildInstance();
build.Settings.Product = Product;
build.Settings.BaseDir = WowDir;
var info = new BuildInfo(Path.Combine(WowDir, ".build.info"), build.Settings, build.cdn);
var entry = info.Entries.First(x => x.Product == Product);
build.Settings.BuildConfig = entry.BuildConfig;
build.Settings.CDNConfig = entry.CDNConfig;
var ribbit = new TACTSharp.VersionServices.Ribbit();
var ver = await ribbit.GetVersionAsync(Product, "us");
build.LoadConfigs(entry.BuildConfig, entry.CDNConfig, ver.ProductConfig);
build.Load();
string buildName = entry.Version;
Console.Error.WriteLine("Loaded " + buildName);

var names = new Dictionary<string, uint>(StringComparer.OrdinalIgnoreCase);
foreach (var line in File.ReadLines(listfile))
{
    int i = line.IndexOf(';');
    if (i > 0 && line.StartsWith("") && line.Contains("dbfilesclient/", StringComparison.OrdinalIgnoreCase))
        names[line[(i + 1)..]] = uint.Parse(line[..i]);
}

// Rows the server sent as hotfixes; new content can arrive this way.
string hotfixes = Path.Combine(WowDir, "_forever_", "Cache", "ADB", "enUS", "DBCache.bin");
IDBCDStorage LoadTable(string table)
{
    var dbcd = new DBCD.DBCD(new TactDbcProvider(build, names), new FilesystemDBDProvider(defsDir));
    var storage = dbcd.Load(table, buildName, Locale.EnUS);
    if (File.Exists(hotfixes)) storage.ApplyingHotfixes(new DBCD.IO.HotfixReader(hotfixes));
    return storage;
}

// New content ships encrypted; the server sends the keys (TactKey + TactKeyLookup),
// and the game keeps them in the hotfix cache. Hand them to TACTSharp so it can decrypt.
{
    var lookups = LoadTable("TactKeyLookup");
    var keyRows = LoadTable("TactKey");
    int added = 0;
    foreach (var kv in (IEnumerable<KeyValuePair<int, DBCDRow>>)keyRows)
    {
        if (!lookups.TryGetValue(kv.Key, out var lookup)) continue;
        var nameBytes = ((byte[])lookup["TACTID"]);
        var key = (byte[])kv.Value["Key"];
        if (key.All(b => b == 0)) continue;
        KeyService.SetKey(BitConverter.ToUInt64(nameBytes), key);
        added++;
    }
    Console.Error.WriteLine($"Keys from hotfix cache: {added}");
}

switch (args[0])
{
    case "db2":
    {
        var storage = LoadTable(args[1]);
        var cols = storage.AvailableColumns;
        using var w = new StreamWriter(args[2], false, new UTF8Encoding(false));
        w.WriteLine(string.Join(",", cols));
        foreach (var kv in (IEnumerable<KeyValuePair<int, DBCDRow>>)storage)
        {
            var row = kv.Value;
            w.WriteLine(string.Join(",", cols.Select(c => Cell(row[c]))));
        }
        Console.Error.WriteLine($"{args[1]}: {storage.Count} rows");
        break;
    }
    case "encinfo":
    {
        var dbcd = new DBCD.DBCD(new TactDbcProvider(build, names), new FilesystemDBDProvider(defsDir));
        var storage = dbcd.Load(args[1], buildName, Locale.EnUS);
        foreach (var kv in storage.GetEncryptedSections())
            Console.WriteLine($"section key {kv.Key:X16}: {kv.Value} records");
        foreach (var kv in storage.GetEncryptedIDs())
            Console.WriteLine($"key {kv.Key:X16}: ids {string.Join(",", kv.Value)}");
        break;
    }
    case "fdid":
    case "fdidlist":
    {
        Directory.CreateDirectory(args[1]);
        var ids = args[0] == "fdid" ? args.Skip(2) : File.ReadLines(args[2]).Where(l => l.Trim().Length > 0);
        int ok = 0, bad = 0;
        foreach (var s in ids)
        {
            try { File.WriteAllBytes(Path.Combine(args[1], s.Trim()), build.OpenFileByFDID(uint.Parse(s.Trim()))); ok++; }
            catch (Exception e) { Console.Error.WriteLine($"{s}: {e.Message}"); bad++; }
        }
        Console.Error.WriteLine($"extracted {ok}, failed {bad}");
        break;
    }
}

static string Cell(object? v)
{
    if (v is null) return "";
    if (v is Array a) return "\"" + string.Join("|", a.Cast<object>().Select(x => Convert.ToString(x, CultureInfo.InvariantCulture))) + "\"";
    var s = Convert.ToString(v, CultureInfo.InvariantCulture) ?? "";
    return s.Contains(',') || s.Contains('"') || s.Contains('\n') ? "\"" + s.Replace("\"", "\"\"").Replace("\n", " ") + "\"" : s;
}

class TactDbcProvider(BuildInstance build, Dictionary<string, uint> names) : IDBCProvider
{
    public Stream StreamForTableName(string tableName, string build_)
        => new MemoryStream(build.OpenFileByFDID(names["dbfilesclient/" + tableName.ToLowerInvariant() + ".db2"]));
}
