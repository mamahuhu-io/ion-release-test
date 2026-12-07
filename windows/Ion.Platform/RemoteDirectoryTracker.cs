using System.Security.Cryptography;
using System.Text;

namespace Ion.Platform;

public sealed record RemoteDirectoryReport(string State,string? Path,long Revision);

/// <summary>Advisory metadata from one SSH session, never a connection identity.
/// Observes bytes without altering VT output or taking another output consumer.</summary>
public sealed class RemoteDirectoryTracker
{
    readonly object gate=new();
    readonly Parser[] parsers=[new(),new()];
    readonly HashSet<string> allowedHosts;
    bool standardDisabled,automaticPreparation;
    public bool AutomaticPreparation {get{lock(gate)return automaticPreparation;}}
    public RemoteDirectoryTracker(params string[] hosts){allowedHosts=hosts.Where(h=>!string.IsNullOrWhiteSpace(h)).Select(h=>h.Trim('[',']').TrimEnd('.')).ToHashSet(StringComparer.OrdinalIgnoreCase);}
    string nonce="";
    RemoteDirectoryReport report=new("disabled",null,0);
    bool closed;
    public event Action? Changed;
    public RemoteDirectoryReport Current {get{lock(gate)return report;}}
    public override string ToString()=>$"RemoteDirectoryTracker {{ State = {Current.State} }}";
    public string PrepareShellCommand()=>PrepareCommand(false);
    internal string PrepareStartupCommand()=>PrepareCommand(true);
    string PrepareCommand(bool automatic)
    {
        string script;
        lock(gate)
        {
            ObjectDisposedException.ThrowIf(closed,this);
            automaticPreparation=automatic;standardDisabled=false;nonce=Convert.ToHexString(RandomNumberGenerator.GetBytes(16));foreach(var parser in parsers)parser.Reset();
            Set("waiting",null);
            using var stream=typeof(RemoteDirectoryTracker).Assembly.GetManifestResourceStream("Ion.Platform.Resources.remote-directory.sh")!;
            using var reader=new StreamReader(stream);script=reader.ReadToEnd().Replace("@ION_NONCE@",nonce,StringComparison.Ordinal);
        }
        Notify();
        // Shared by session startup and the explicit idle-prompt fallback. This
        // method only prepares a generation; it never sends or logs the command.
        return "eval \"$(printf '%s' '"+Convert.ToBase64String(Encoding.UTF8.GetBytes(script))+"' | base64 -d)\"";
    }
    internal string StartupFailureReport {get{lock(gate)return $$"""printf '\033]1337;SetUserVar=IonCwd_{{nonce}}=ZGlzYWJsZWQ=\007'""";}}
    internal void AbandonPreparation()
    {lock(gate){if(closed)return;automaticPreparation=false;nonce="";standardDisabled=false;foreach(var parser in parsers)parser.Reset();Set("disabled",null);}Notify();}
    void Set(string state,string? path){if(report.State!=state||report.Path!=path)report=new(state,path,report.Revision+1);}
    void Notify(){foreach(Action changed in Changed?.GetInvocationList()??[])try{changed();}catch{}}
    public void Input()
    {bool changed;lock(gate){long before=report.Revision;if(!closed&&(nonce.Length>0||report.State=="ready"))Set("busy",null);changed=before!=report.Revision;}if(changed)Notify();}
    public void Close()
    {lock(gate){if(closed)return;closed=true;nonce="";foreach(var parser in parsers)parser.Reset();Set("closed",null);}Notify();}
    public void Observe(ReadOnlySpan<byte> bytes,int stream=0)
    {
        if(stream is <0 or >1)throw new ArgumentOutOfRangeException(nameof(stream));
        bool changed;
        lock(gate)
        {
            if(closed||(nonce.Length==0&&(allowedHosts.Count==0||standardDisabled)))return;
            long before=report.Revision;
            foreach(byte b in bytes)if(parsers[stream].Byte(b) is {} text)Accept(text);
            changed=before!=report.Revision;
        }
        if(changed)Notify();
    }
    void Accept(string text)
    {
        if(nonce.Length==0){AcceptStandard(text);return;}
        string prefix="1337;SetUserVar=IonCwd_"+nonce+"=";
        if(!text.StartsWith(prefix,StringComparison.Ordinal))return;
        try
        {
            string value=new UTF8Encoding(false,true).GetString(Convert.FromBase64String(text[prefix.Length..]));
            if(value=="disabled"){nonce="";standardDisabled=true;Set(value,null);return;}
            if(value is "busy" or "suspended"){Set(value,null);return;}
            if(!value.StartsWith("cwd:/",StringComparison.Ordinal))return;
            string path=value[4..];
            if(path.EnumerateRunes().Any(r=>Rune.IsControl(r)||Rune.GetUnicodeCategory(r) is System.Globalization.UnicodeCategory.Format or System.Globalization.UnicodeCategory.LineSeparator or System.Globalization.UnicodeCategory.ParagraphSeparator))return;
            _=SFTPPath.Encode(path);Set("ready",path);
        }
        catch(Exception ex)when(ex is FormatException or ArgumentException or IOException){}
    }
    void AcceptStandard(string text)
    {
        if(standardDisabled||!text.StartsWith("7;",StringComparison.Ordinal))return;
        string value=text[2..];bool kitty=value.StartsWith("kitty-shell-cwd://",StringComparison.Ordinal);
        if(!kitty&&!value.StartsWith("file://",StringComparison.Ordinal))return;
        int start=kitty?"kitty-shell-cwd://".Length:"file://".Length;int slash=value.IndexOf('/',start);if(slash<0)return;
        string authority=value[start..slash];
        // Match only the configured endpoint/alias; never DNS-resolve, accept local
        // fallback hosts, userinfo, ports, query strings or nested-host rebinding.
        if(authority.Length==0||authority.Contains('@')||authority.Contains('%')||(!authority.StartsWith('[')&&authority.Contains(':'))||authority.StartsWith('[')&&!authority.EndsWith(']'))return;
        if(!allowedHosts.Contains(authority.Trim('[',']').TrimEnd('.'))){Set("suspended",null);return;}
        string path;
        try
        {
            string encoded=value[slash..];if(encoded.Contains('?')||encoded.Contains('#'))return;
            // Kitty reports the literal UTF-8 path; file URLs use percent encoding.
            if(!kitty)for(int i=0;i<encoded.Length;i++)if(encoded[i]=='%'&&(i+2>=encoded.Length||!Uri.IsHexDigit(encoded[i+1])||!Uri.IsHexDigit(encoded[i+2])))return;
            if(kitty)path=encoded;
            else
            {
                var bytes=Encoding.UTF8.GetBytes(encoded);var decoded=new List<byte>(bytes.Length);
                for(int i=0;i<bytes.Length;i++){if(bytes[i]=='%'){decoded.Add(Convert.ToByte(Encoding.ASCII.GetString(bytes,i+1,2),16));i+=2;}else decoded.Add(bytes[i]);}
                path=new UTF8Encoding(false,true).GetString(decoded.ToArray());
            }
            if(!path.StartsWith('/')||path.EnumerateRunes().Any(r=>Rune.IsControl(r)||Rune.GetUnicodeCategory(r) is System.Globalization.UnicodeCategory.Format or System.Globalization.UnicodeCategory.LineSeparator or System.Globalization.UnicodeCategory.ParagraphSeparator))return;
            _=SFTPPath.Encode(path);Set("ready",path);
        }
        catch(Exception ex)when(ex is ArgumentException or IOException){}
    }
    // OSC only, with bounded payload; DCS/SOS/PM/APC pass-through strings cannot
    // smuggle an inner OSC. No data is removed from the actual terminal stream.
    sealed class Parser
    {
        int state;bool escaped,overflow;
        readonly List<byte> value=[];
        string? Decode(){try{return new UTF8Encoding(false,true).GetString(value.ToArray());}catch(DecoderFallbackException){return null;}}
        public void Reset(){state=0;escaped=overflow=false;value.Clear();}
        public string? Byte(byte b)
        {
            if(state==0){if(b==27)state=1;return null;}
            if(state==1)
            {state=b switch{(byte)']'=>2,(byte)'P' or (byte)'X' or (byte)'^' or (byte)'_'=>3,27=>1,_=>0};escaped=false;return null;}
            if(b is 24 or 26){Reset();return null;}
            if(escaped)
            {
                if(b=='\\'){string? text=state==2&&!overflow?Decode():null;Reset();return text;}
                // An ESC other than ST aborts the OSC; treat following char as
                // an escape introducer, matching terminal control boundaries.
                if(state==2){Reset();state=1;return Byte(b);}
                escaped=b==27;return null;
            }
            if(b==27){escaped=true;return null;}
            if(state==3)return null;
            if(b==7){string? text=overflow?null:Decode();Reset();return text;}
            if(b<32 || b==127){overflow=true;return null;}
            if(value.Count>=24000){overflow=true;return null;}
            if(!overflow)value.Add(b);return null;
        }
    }
}
