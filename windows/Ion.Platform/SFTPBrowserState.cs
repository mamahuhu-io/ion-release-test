namespace Ion.Platform;

// One instance per connected session. Only a successful listing commits a directory.
// Selection uses raw ordinal names, never rendered/escaped labels or list indexes.
public sealed class SFTPBrowserState
{
    readonly HashSet<string> selected=new(StringComparer.Ordinal);
    SFTPEntry[] items=[];
    public string? Directory {get;private set;}
    public string Filter {get;set;}="";
    public bool ShowHidden {get;set;}=true;
    public SFTPEntry[] Visible=>items.Where(e=>(ShowHidden || !e.Name.StartsWith('.')) && e.Name.Contains(Filter,StringComparison.OrdinalIgnoreCase)).ToArray();
    public int EligibleCount=>items.Count(e=>ShowHidden || !e.Name.StartsWith('.'));
    public SFTPEntry[] Selected=>items.Where(e=>selected.Contains(e.Name)).ToArray();
    public int HiddenSelectedCount=>selected.Count-Visible.Count(e=>selected.Contains(e.Name));
    public bool IsSelected(string name)=>selected.Contains(name);
    public void Commit(SFTPDirectory listing)
    {
        if(Directory!=listing.Path){selected.Clear();Filter="";}
        Directory=listing.Path;
        items=listing.Entries.OrderBy(e=>e.IsDirectory?0:1).ThenBy(e=>e.Name,StringComparer.OrdinalIgnoreCase).ThenBy(e=>e.Name,StringComparer.Ordinal).ToArray();
        selected.IntersectWith(items.Select(e=>e.Name));
    }
    public void SelectVisible(IEnumerable<string> names)
    {
        var visible=Visible.Select(e=>e.Name).ToHashSet(StringComparer.Ordinal);
        selected.ExceptWith(visible);selected.UnionWith(names.Where(visible.Contains));
    }
    public void SelectAllVisible()=>selected.UnionWith(Visible.Select(e=>e.Name));
    public void SelectOnly(string name)
    {selected.Clear();if(items.Any(e=>e.Name==name))selected.Add(name);}
    public void ClearSelection()=>selected.Clear();
}
