using System.Diagnostics;
namespace Ion.Platform;

public sealed record SFTPTextPair(string? Local,string? Remote,int? LocalLine,int? RemoteLine,string Kind);
public sealed record SFTPTextSegment(string Left,string Right,string LocalNumber,string RemoteNumber,int Pair,int LocalOffset,int RemoteOffset,string Kind);
public sealed record SFTPTextDifference(int FirstRow,int LastRow,int? LocalStart,int? LocalEnd,int? RemoteStart,int? RemoteEnd);
public sealed record SFTPTextSearch(int[] Targets,HashSet<int> Highlighted);

// Matches macOS: trim equal edges, bounded LCS, pair changed runs, then group
// consecutive non-equal rows. Search and diff cursors are deliberately separate.
public sealed class SFTPTextComparison
{
    public IReadOnlyList<SFTPTextPair> Pairs {get;}
    public IReadOnlyList<SFTPTextSegment> Rows {get;}
    public IReadOnlyList<SFTPTextDifference> Differences {get;}
    public bool ComparisonAvailable {get;}
    public SFTPTextComparison(string? local,string? remote)
    {
        var a=Lines(local);var b=Lines(remote);var pairs=new List<SFTPTextPair>();
        void Add(int? i,int? j)=>pairs.Add(new(i.HasValue?a[i.Value]:null,j.HasValue?b[j.Value]:null,i+1,j+1,i==null?"added":j==null?"removed":a[i.Value]==b[j.Value]?"equal":"changed"));
        int prefix=0,suffix=0;while(prefix<Math.Min(a.Length,b.Length)&&a[prefix]==b[prefix])prefix++;
        while(suffix<Math.Min(a.Length,b.Length)-prefix&&a[^(suffix+1)]==b[^(suffix+1)])suffix++;
        int n=a.Length-prefix-suffix,m=b.Length-prefix-suffix;
        ComparisonAvailable=(long)(n+1)*(m+1)<=1_000_000;
        var timer=Stopwatch.StartNew();int[] table=[];
        if(ComparisonAvailable){table=new int[(n+1)*(m+1)];for(int i=n-1;i>=0&&ComparisonAvailable;i--){if(timer.ElapsedMilliseconds>1000){ComparisonAvailable=false;break;}for(int j=m-1;j>=0;j--)table[i*(m+1)+j]=a[prefix+i]==b[prefix+j]?table[(i+1)*(m+1)+j+1]+1:Math.Max(table[(i+1)*(m+1)+j],table[i*(m+1)+j+1]);}}
        if(!ComparisonAvailable){for(int i=0;i<Math.Max(a.Length,b.Length);i++)Add(i<a.Length?i:null,i<b.Length?i:null);}
        else{
            for(int x=0;x<prefix;x++)Add(x,x);
            int i=0,j=0;var removed=new List<int>();var added=new List<int>();
            void Flush(){for(int k=0;k<Math.Max(removed.Count,added.Count);k++)Add(k<removed.Count?removed[k]:null,k<added.Count?added[k]:null);removed.Clear();added.Clear();}
            while(i<n||j<m){if(i<n&&j<m&&a[prefix+i]==b[prefix+j]){Flush();Add(prefix+i++,prefix+j++);}else if(i<n&&(j==m||table[(i+1)*(m+1)+j]>=table[i*(m+1)+j+1]))removed.Add(prefix+i++);else added.Add(prefix+j++);}Flush();
            for(int x=0;x<suffix;x++)Add(a.Length-suffix+x,b.Length-suffix+x);
        }
        Pairs=pairs;var rows=new List<SFTPTextSegment>();
        for(int i=0;i<pairs.Count;i++){var p=pairs[i];var l=Parts(p.Local);var r=Parts(p.Remote);for(int k=0;k<Math.Max(l.Count,r.Count);k++)rows.Add(new(k<l.Count?l[k].Text:"",k<r.Count?r[k].Text:"",p.LocalLine==null||k>=l.Count?"":k==0?p.LocalLine.ToString()!:"↳",p.RemoteLine==null||k>=r.Count?"":k==0?p.RemoteLine.ToString()!:"↳",i,k<l.Count?l[k].Offset:-1,k<r.Count?r[k].Offset:-1,p.Kind=="changed"&&(k<l.Count?l[k].Text:"")== (k<r.Count?r[k].Text:"")?"equal":p.Kind));}
        Rows=rows;var differences=new List<SFTPTextDifference>();
        if(ComparisonAvailable){int begin=-1;for(int i=0;i<=rows.Count;i++){if(i<rows.Count&&rows[i].Kind!="equal"){if(begin<0)begin=i;}else if(begin>=0){var group=rows.GetRange(begin,i-begin).Select(x=>pairs[x.Pair]).ToArray();var ls=group.Where(x=>x.LocalLine!=null).Select(x=>x.LocalLine!.Value).ToArray();var rs=group.Where(x=>x.RemoteLine!=null).Select(x=>x.RemoteLine!.Value).ToArray();differences.Add(new(begin,i-1,ls.Length>0?ls.Min():null,ls.Length>0?ls.Max():null,rs.Length>0?rs.Min():null,rs.Length>0?rs.Max():null));begin=-1;}}}
        Differences=differences;
    }
    public SFTPTextSearch Search(string query)
    {
        if(query.Length==0)return new([],[]);var targets=new List<int>();var highlights=new HashSet<int>();
        for(int p=0,index=0;p<Pairs.Count;p++){
            var pair=Pairs[p];int l=pair.Local?.IndexOf(query,StringComparison.OrdinalIgnoreCase)??-1,r=pair.Remote?.IndexOf(query,StringComparison.OrdinalIgnoreCase)??-1;int? first=null;
            while(index<Rows.Count&&Rows[index].Pair==p){var row=Rows[index];bool Match(int offset,int length,int match)=>offset>=0&&match>=0&&offset<match+query.Length&&offset+length>match;if(Match(row.LocalOffset,row.Left.Length,l)||Match(row.RemoteOffset,row.Right.Length,r)){first??=index;highlights.Add(index);}index++;}if(first.HasValue)targets.Add(first.Value);
        }
        return new(targets.ToArray(),highlights);
    }
    static string[] Lines(string? text){if(string.IsNullOrEmpty(text))return [];var lines=text.Replace("\r\n","\n").Replace('\r','\n').Split('\n');return lines[^1].Length==0?lines[..^1]:lines;}
    static List<(string Text,int Offset)> Parts(string? text){var result=new List<(string,int)>();text??="";for(int start=0;start<text.Length;){int length=Math.Min(256,text.Length-start);if(start+length<text.Length&&char.IsHighSurrogate(text[start+length-1]))length++;result.Add((text.Substring(start,length),start));start+=length;}if(result.Count==0)result.Add(("",0));return result;}
}

public sealed class SFTPTextNavigation
{
    public int DifferenceIndex {get;private set;}=-1;
    public int SearchIndex {get;private set;}=-1;
    public void Reset(int differences){DifferenceIndex=differences>0?0:-1;SearchIndex=-1;}
    public void ResetSearch(int matches)=>SearchIndex=matches>0?0:-1;
    public bool MoveDifference(int count,bool forward){int previous=DifferenceIndex;DifferenceIndex=Next(previous,count,forward);return count>0&&previous>=0&&(forward?previous==count-1:previous==0);}
    public void MoveSearch(int count,bool forward)=>SearchIndex=Next(SearchIndex,count,forward);
    static int Next(int current,int count,bool forward)=>count==0?-1:current<0||current>=count?forward?0:count-1:(current+(forward?1:count-1))%count;
}
