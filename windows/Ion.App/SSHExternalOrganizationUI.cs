using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    async Task OrganizeExternal(SSHCatalogEntry row)
    {
        var expected=snapshot;if(expected==null||expected.ReadOnly||!vault.IsUnlocked||Busy||row.Managed)return;
        var name=new TextBox{Header=L("显示名称","Display name"),Text=row.Title==row.Alias?"":row.Title,MaxLength=400};var tags=new TextBox{Header=L("标签（逗号分隔）","Tags (comma separated)"),Text=string.Join(",",row.Tags),MaxLength=8192};var favorite=new CheckBox{Content=L("收藏","Favorite"),IsChecked=row.Favorite};var group=new ComboBox{Header=L("分组","Group"),HorizontalAlignment=HorizontalAlignment.Stretch};var options=new[]{new GroupOption(null,L("未分组","Ungrouped"))}.Concat(expected.Groups.Select(g=>new GroupOption(g.Id,GroupLabel(expected.Groups,g)))).ToArray();group.ItemsSource=options;group.SelectedItem=options.FirstOrDefault(g=>g.Id==row.GroupId)??options[0];
        var content=new StackPanel{Spacing=12};content.Children.Add(new TextBlock{Text=L("仅保存本机附加信息，不修改外部配置、不作为保险库主机上传。保险库锁定时这些附加信息隐藏，外部连接仍可使用。","Local organization only. The external file is not modified and this host is not uploaded. Organization is hidden while locked; external connections remain available."),TextWrapping=TextWrapping.Wrap});foreach(var c in new UIElement[]{name,group,tags,favorite})content.Children.Add(c);var error=new TextBlock{TextWrapping=TextWrapping.Wrap};content.Children.Add(error);
        bool Dirty()=>name.Text!=(row.Title==row.Alias?"":row.Title)||tags.Text!=string.Join(",",row.Tags)||favorite.IsChecked!=row.Favorite||(group.SelectedItem as GroupOption)?.Id!=row.GroupId;
        await FormAsync(Form(L("整理外部主机","Organize external host"),content,L("保存","Save")),Dirty,()=>{name.Text=tags.Text="";group.ItemsSource=null;},()=>{string title=name.Text,labels=tags.Text;var id=(group.SelectedItem as GroupOption)?.Id;bool star=favorite.IsChecked==true;return vault.EditCatalogAsync(expected,d=>SSHHostEditing.OrganizeExternal(d,row,title,labels,id,star),operation!.Token);},error);
    }
    async Task AssignToCurrentGroup()
    {
        var expected=snapshot;var target=(groups.SelectedItem as GroupOption)?.Id;if(expected==null||target==null||Busy)return;
        var choices=expected.Entries.Concat(SSHCatalog.OrganizeExternal(expected,external)).Where(r=>r.GroupId!=target).Select(r=>new SSHConnectionRow(r)).ToArray();var select=new ListView{ItemsSource=choices,ItemTemplate=list.ItemTemplate,SelectionMode=ListViewSelectionMode.Extended,MaxHeight=260};var content=new StackPanel{Spacing=10};content.Children.Add(new TextBlock{Text=L("选择要移入当前分组的主机：","Choose hosts to move into the current group: ")+((GroupOption)groups.SelectedItem).Label,TextWrapping=TextWrapping.Wrap});content.Children.Add(select);var error=new TextBlock{TextWrapping=TextWrapping.Wrap};content.Children.Add(error);var dialog=Form(L("选择已有主机","Choose existing hosts"),content,L("移动","Move"));dialog.IsPrimaryButtonEnabled=false;select.SelectionChanged+=(_,_)=>dialog.IsPrimaryButtonEnabled=select.SelectedItems.Count>0;
        await FormAsync(dialog,()=>false,()=>select.ItemsSource=null,()=>{var selected=select.SelectedItems.OfType<SSHConnectionRow>().Select(r=>r.Entry).ToArray();return vault.EditCatalogAsync(expected,d=>SSHHostEditing.Move(d,selected,target),operation!.Token);},error,()=>select.SelectedItems.Count>0);
    }
}
