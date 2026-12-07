using System.Text;
namespace Ion.Platform;

public sealed record SFTPSyncOptions(bool IncludesHidden=false,bool ComparesContents=false,bool DeletesTargetOnly=false,string Exclusions="")
{
    public string[] ParseExclusions()
    {
        var result=new List<string>();var value=new StringBuilder();bool quoted=false,closed=false,started=false;
        void Add()
        {
            string path=started?value.ToString():value.ToString().Trim();
            if(started&&path.Length==0)throw new InvalidDataException("An excluded path cannot be empty.");
            if(path.Length>0)
            {
                path=path.Replace('\\','/');
                if(path.StartsWith('/')||path.Contains(':')||path.Split('/').Any(p=>p is "" or "." or ".." || p.IndexOfAny(['*','?'])>=0))throw new InvalidDataException("Use relative excluded paths without wildcards or parent components.");
                result.Add(path);
            }
            value.Clear();closed=started=false;
        }
        for(int i=0;i<Exclusions.Length;i++)
        {
            char c=Exclusions[i];
            if(quoted){if(c=='"'){if(i+1<Exclusions.Length&&Exclusions[i+1]=='"'){value.Append('"');i++;}else{quoted=false;closed=true;}}else value.Append(c);}
            else if(c is ';' or '\n' or '\r')Add();
            else if(closed){if(!char.IsWhiteSpace(c))throw new InvalidDataException("Separate excluded paths after a closing quote.");}
            else if(c=='"'&&value.ToString().Trim().Length==0){value.Clear();started=quoted=true;}
            else value.Append(c);
        }
        if(quoted)throw new InvalidDataException("Close the quote around the excluded path.");Add();return result.Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
    }
    internal bool Includes(string relative,string[] exclusions)
    {
        relative=relative.Replace('\\','/');if(relative==".")return true;
        if(!IncludesHidden&&relative.Split('/').Any(p=>p.StartsWith('.')))return false;
        return !exclusions.Any(e=>relative.Equals(e,StringComparison.OrdinalIgnoreCase)||relative.StartsWith(e+"/",StringComparison.OrdinalIgnoreCase));
    }
}
