using System.Text;
using System.Text.RegularExpressions;

namespace Ion.Platform.SSHBridge;

public sealed record SSHExternalResolution(SSHBridgeTarget? Target,SSHHost[] Route,string? NativeReason,bool HasExplicitHost=false);

/// <summary>A deliberately bounded subset. Never executes config, ssh -G or Match exec.
/// Unknown applicable semantics return the entire original invocation to OpenSSH.</summary>
public static class SSHExternalConfig
{
    sealed class Unsupported(string message) : Exception(message);
    static readonly string[] keys=["hostname","user","port","identityfile","proxyjump","preferredauthentications","identitiesonly"];
    public static SSHExternalResolution Resolve(string[] args,string? home=null,string? systemConfig=null)
    {
        try
        {
            home??=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            systemConfig??=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"ssh","ssh_config");
            if(args.Length is <1 or >24 || args.Any(a=>a.Length>1024 || a.Any(char.IsControl)))throw new Unsupported("Unsupported command size.");
            var overrides=new Dictionary<string,string>();string? destination=null;
            for(int i=0;i<args.Length;i++)
            {
                string a=args[i];
                if(a=="--" && destination==null){if(++i!=args.Length-1)throw new Unsupported("Remote commands use native SSH.");destination=args[i];break;}
                if(a.StartsWith('-'))
                {
                    if(a.Length<2 || destination!=null)throw new Unsupported("Unsupported option placement.");
                    string key=a[1] switch{'p'=>"port",'l'=>"user",'i'=>"identityfile",'J'=>"proxyjump",'F'=>"configfile",_=>throw new Unsupported("This option uses native SSH.")};
                    string value=a.Length>2?a[2..]:++i<args.Length?args[i]:throw new Unsupported("Missing option value.");
                    if(!overrides.TryAdd(key,value))throw new Unsupported("Repeated command option uses native SSH.");
                }
                else {if(destination!=null)throw new Unsupported("Remote commands use native SSH.");destination=a;}
            }
            if(string.IsNullOrWhiteSpace(destination))throw new Unsupported("Missing destination.");
            var (alias,user)=Destination(destination);
            if(user!=null)overrides["user"]=user;
            string[] configFiles=[Path.Combine(home,".ssh","config"),systemConfig];
            if(overrides.Remove("configfile",out string? specified))
            {
                if(specified=="none")configFiles=[];
                else
                {
                    if(!Path.IsPathFullyQualified(specified)||!File.Exists(specified))throw new Unsupported("Unavailable explicit configuration.");
                    configFiles=[specified];
                }
            }
            var texts=new List<string>();
            foreach(string path in configFiles)
            {
                if(!File.Exists(path))continue;
                if(new FileInfo(path).Length>1024*1024)throw new Unsupported("Configuration exceeds supported size.");
                texts.Add(File.ReadAllText(path,new UTF8Encoding(false,true)));
            }
            bool explicitHost=false;var route=new List<SSHHost>();var active=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            void Visit(string name,Dictionary<string,string> command,int depth)
            {
                if(depth>8 || route.Count>=9 || !active.Add(name))throw new Unsupported("Jump cycle or excessive route.");
                var fields=new Dictionary<string,string>(command,StringComparer.OrdinalIgnoreCase);
                foreach(string text in texts)Read(text,name,fields,depth==0?()=>explicitHost=true:null);
                string hostname=fields.GetValueOrDefault("hostname",name),login=fields.GetValueOrDefault("user",Environment.UserName);
                if(!int.TryParse(fields.GetValueOrDefault("port","22"),out int port)||port is <1 or >65535)throw new Unsupported("Invalid port.");
                if(hostname.Any(c=>char.IsWhiteSpace(c)||c is '%' or '$' or '/' or '\\') || hostname.StartsWith('-'))throw new Unsupported("Unsupported hostname expansion.");
                string identity=fields.GetValueOrDefault("identityfile","");
                if(identity.Length>0)identity=Identity(identity,home);
                else
                {
                    var defaults=new[]{"id_ed25519","id_ecdsa","id_rsa","id_ed25519_sk","id_ecdsa_sk"}.Select(n=>Path.Combine(home,".ssh",n)).Where(File.Exists).ToArray();
                    if(defaults.Length>1 || defaults.Any(p=>p.EndsWith("_sk")))throw new Unsupported("Multiple or hardware identities use native SSH.");
                    identity=defaults.FirstOrDefault()??"";
                }
                if(identity.Length>0 && (File.Exists(identity+"-cert.pub") || !File.Exists(identity)))throw new Unsupported("Certificates or unavailable identity use native SSH.");
                string authentication="automatic";
                string preferred=fields.GetValueOrDefault("preferredauthentications","");
                string only=fields.GetValueOrDefault("identitiesonly","no");
                if(preferred.Length>0 || only!="no")
                {
                    if(preferred=="password" && only=="no")authentication="password";
                    else if(preferred=="publickey" && only=="yes" && identity.Length>0)authentication="privateKey";
                    else throw new Unsupported("This authentication policy uses native SSH.");
                }
                string jump=fields.GetValueOrDefault("proxyjump","");
                if(jump.Length>0 && jump!="none")
                {
                    foreach(string item in jump.Split(','))
                    {
                        string endpoint=item;var jumpFields=new Dictionary<string,string>();
                        int colon=endpoint.LastIndexOf(':');
                        if(colon>=0){jumpFields["port"]=endpoint[(colon+1)..];endpoint=endpoint[..colon];}
                        var (jumpAlias,jumpUser)=Destination(endpoint);if(jumpUser!=null)jumpFields["user"]=jumpUser;
                        Visit(jumpAlias,jumpFields,depth+1);
                    }
                }
                var connection=new SSHConnection{Alias=name,Hostname=hostname,User=login,Port=port,IdentityFile=identity};
                SSHDocument.ConnectionCheck(connection);
                if(route.Any(h=>h.Connection.Alias.Equals(name,StringComparison.OrdinalIgnoreCase)))throw new Unsupported("Repeated jump destination.");
                if(route.Count>=9)throw new Unsupported("Excessive route.");
                route.Add(new(){Connection=connection,Authentication=authentication});active.Remove(name);
            }
            Visit(alias,overrides,0);
            var target=new SSHBridgeTarget("openssh",alias){Arguments=args.ToArray()};target.Validate();
            return new(target,route.ToArray(),null,explicitHost);
        }
        catch(Exception ex)when(ex is Unsupported or IOException or UnauthorizedAccessException or ArgumentException or DecoderFallbackException or RegexMatchTimeoutException)
        {return new(null,[],ex is Unsupported?ex.Message:"Configuration cannot be safely resolved.");}
    }
    static (string,string?) Destination(string value)
    {
        int at=value.LastIndexOf('@');string alias=at<0?value:value[(at+1)..],user=at<0?"":value[..at];
        if(alias.Length is <1 or >256 || alias.StartsWith('-') || alias.Any(c=>char.IsWhiteSpace(c)||c is '/' or '\\' or '%' or '$' or '@') || at>=0 && user.Length==0)
            throw new Unsupported("Unsupported destination syntax.");
        // URI syntax and bracketed IPv6 are left to native SSH; bare IPv6 works.
        if(alias.Contains('[')||alias.Contains(']'))throw new Unsupported("URI or bracketed address uses native SSH.");
        return(alias,at<0?null:user);
    }
    static string Identity(string value,string home)
    {
        if(value.Contains('%')||value.Contains('$')||value=="none")throw new Unsupported("Identity expansion uses native SSH.");
        if(value.StartsWith("~/")||value.StartsWith("~\\"))value=Path.Combine(home,value[2..]);
        if(!Path.IsPathFullyQualified(value))throw new Unsupported("Relative identity uses native SSH.");
        return Path.GetFullPath(value);
    }
    static void Read(string text,string alias,Dictionary<string,string> fields,Action? declared=null)
    {
        bool applies=true;bool identitySeen=false;
        foreach(string line in text.Split('\n'))
        {
            var parts=Tokens(line.TrimEnd('\r'));if(parts.Count==0)continue;
            string key=parts[0].ToLowerInvariant();var values=parts.Skip(1).ToArray();
            if(key=="match")throw new Unsupported("Match configuration uses native SSH.");
            if(key=="host")
            {
                if(values.Length==0)throw new Unsupported("Invalid Host block.");
                bool Match(string pattern)=>Regex.IsMatch(alias,"\\A"+Regex.Escape(pattern).Replace("\\*",".*").Replace("\\?",".")+"\\z",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant,TimeSpan.FromMilliseconds(50));
                applies=values.Any(p=>!p.StartsWith('!')&&Match(p))&&!values.Any(p=>p.StartsWith('!')&&Match(p[1..]));if(applies&&values.Any(p=>!p.StartsWith('!')&&p!="*"&&Match(p)))declared?.Invoke();continue;
            }
            if(!applies)continue;
            if(!keys.Contains(key)||values.Length!=1)throw new Unsupported("Applicable configuration contains unsupported directives.");
            // IdentityFile is additive in OpenSSH, unlike first-value options.
            if(key=="identityfile")
            {
                if(identitySeen || fields.ContainsKey(key))throw new Unsupported("Multiple identities use native SSH.");identitySeen=true;
            }
            fields.TryAdd(key,values[0]);
        }
    }
    static List<string> Tokens(string line)
    {
        line=Regex.Replace(line,@"^(\s*[^\s=]+)\s*=\s*", "$1 ");
        var tokens=new List<string>();var value=new StringBuilder();bool quoted=false,started=false;
        for(int i=0;i<line.Length;i++)
        {
            char c=line[i];
            if(c=='\\' && i+1<line.Length && (line[i+1]=='"' || !quoted && char.IsWhiteSpace(line[i+1])))throw new Unsupported("Escaped configuration uses native SSH.");
            if(c=='"'){quoted=!quoted;started=true;continue;}
            if(!quoted && c=='#')break;
            if(!quoted && (char.IsWhiteSpace(c)||c=='=' && tokens.Count==0))
            {if(started){tokens.Add(value.ToString());value.Clear();started=false;}continue;}
            if(c=='\'')throw new Unsupported("Single-quoted configuration uses native SSH.");
            if(c=='\0')throw new Unsupported("Invalid configuration.");
            value.Append(c);started=true;
        }
        if(quoted)throw new Unsupported("Unbalanced configuration quoting.");
        if(started)tokens.Add(value.ToString());return tokens;
    }
}
