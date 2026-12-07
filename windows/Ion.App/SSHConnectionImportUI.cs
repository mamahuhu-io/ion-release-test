using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using static Ion.Platform.UILanguage;
namespace Ion.App;

public sealed record SSHImportRow(string Alias,string Endpoint,bool Conflict)
{
    public string Title=>SFTPEntry.DisplayText(Alias)+" · "+(Conflict?L("已存在，保留原主机","Exists; retain original"):L("新增保险库主机","New vault host"));
    public string Detail=>SFTPEntry.DisplayText(Endpoint);
}
sealed partial class SSHConnectionsPage
{
    readonly Button importButton=new(){Content=L("导入 SSH config…","Import SSH config…"),IsEnabled=false};
    void AddImportButton(FlowPanel actions){actions.Children.Add(importButton);importButton.Click+=async(_,_)=>await ImportHosts();}
    async Task ImportHosts(string? selectedFile=null)
    {
        var expected=snapshot;if(expected==null||expected.ReadOnly||!vault.IsUnlocked||Busy){Report(L("请先解锁可编辑的保险库再导入。","Unlock a writable vault before importing."));return;}
        SSHConfigImportPlan? plan=null;busy=true;operation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        try
        {
            if(selectedFile==null){var picker=new Windows.Storage.Pickers.FileOpenPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,owner);picker.FileTypeFilter.Add("*");var file=await picker.PickSingleFileAsync();if(file==null)return;selectedFile=file.Path;}
            if(!ReferenceEquals(snapshot,expected)||!vault.IsUnlocked||closed)return;Report(L("正在只读检查配置…","Reading configuration without modifying it…"));plan=await SSHConfigImportPlan.ReadAsync(selectedFile,operation.Token);
            if(!ReferenceEquals(snapshot,expected)||!vault.IsUnlocked||closed)return;
        }
        catch(Exception ex){Report(ex is OperationCanceledException?L("导入预览已取消。","Import preview cancelled."):ex.Message);}
        finally{busy=false;operation.Dispose();operation=null;Selection();}
        if(plan==null)return;
        var aliases=expected.Entries.Select(r=>r.Alias).ToHashSet(StringComparer.Ordinal);var choices=plan.Preview.Hosts.Select(h=>new SSHImportRow(h.Connection.Alias,$"{h.Connection.User}@{h.Connection.Hostname}:{h.Connection.Port}",aliases.Contains(h.Connection.Alias))).ToArray();
        var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=L("来源文件：","Source file: ")+SFTPEntry.DisplayText(plan.Path),TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true});body.Children.Add(new TextBlock{Text=global::Ion.Platform.UILanguage.F($"预览 {choices.Length} 项；冲突 {choices.Count(r=>r.Conflict)} 项。默认只选择新增主机。源文件保持原样，导入后显示为独立的保险库来源。",$"Preview: {choices.Length} hosts; {choices.Count(r=>r.Conflict)} conflicts. Only new hosts are selected by default. The source file is retained; imports become independent vault entries."),TextWrapping=TextWrapping.Wrap});
        var list=new ListView{Height=210,SelectionMode=ListViewSelectionMode.Extended,HorizontalContentAlignment=HorizontalAlignment.Stretch,ItemsSource=choices};list.ItemTemplate=(DataTemplate)XamlReader.Load("""<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><StackPanel Spacing="4" Padding="4,6"><TextBlock Text="{Binding Title}" TextTrimming="CharacterEllipsis"/><TextBlock Text="{Binding Detail}" TextTrimming="CharacterEllipsis" Opacity="0.75"/></StackPanel></DataTemplate>""");body.Children.Add(list);
        var group=new ComboBox{Header=L("导入到分组","Import into group"),HorizontalAlignment=HorizontalAlignment.Stretch};var groups=new[]{new GroupOption(null,L("未分组","Ungrouped"))}.Concat(expected.Groups.Select(g=>new GroupOption(g.Id,GroupLabel(expected.Groups,g)))).ToArray();group.ItemsSource=groups;group.SelectedIndex=0;body.Children.Add(group);
        var warning=new TextBlock{TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true,Text=L("已忽略的配置：","Ignored configuration: ")+string.Join("\n",plan.Preview.Warnings.Take(40))+(plan.Preview.Warnings.Length>40?L("\n…其余忽略项未展示","\n…additional ignored items omitted"):"")};warning.Visibility=plan.Preview.Warnings.Length==0?Visibility.Collapsed:Visibility.Visible;body.Children.Add(warning);
        var acknowledge=new CheckBox{Name="ImportAcknowledgement",Content=L("已核对忽略项及目标值，按当前预览创建保险库主机","I reviewed ignored settings and destination values; create vault hosts from this preview"),IsChecked=plan.Preview.Warnings.Length==0,Visibility=plan.Preview.Warnings.Length==0?Visibility.Collapsed:Visibility.Visible};body.Children.Add(acknowledge);
        body.Children.Add(new TextBlock{Text=L("已有别名不覆盖。跳板必须已存在或一起导入；私钥需在本机核对绑定。如需换文件，请取消后重新导入。","Existing aliases are never overwritten. Jump hosts must already exist or be included; review local key bindings. To change files, cancel and start a new import."),TextWrapping=TextWrapping.Wrap});var error=new TextBlock{TextWrapping=TextWrapping.Wrap};body.Children.Add(error);
        var dialog=Form(L("预览 SSH config 导入","Review SSH config import"),body,L("确认导入","Import selected"));bool Valid()=>list.SelectedItems.Count>0&&!list.SelectedItems.OfType<SSHImportRow>().Any(r=>r.Conflict)&&acknowledge.IsChecked==true;
        void Update()=>dialog.IsPrimaryButtonEnabled=Valid();list.SelectionChanged+=(_,_)=>Update();acknowledge.Checked+=(_,_)=>Update();acknowledge.Unchecked+=(_,_)=>Update();foreach(var row in choices.Where(r=>!r.Conflict))list.SelectedItems.Add(row);Update();
        await FormAsync(dialog,()=>false,()=>{list.ItemsSource=null;group.ItemsSource=null;acknowledge.IsChecked=false;},async()=>
        {
            if(!Valid())throw new InvalidOperationException(L("仅选择新增主机，并核对忽略项。","Select only new hosts and review ignored settings."));var selected=list.SelectedItems.OfType<SSHImportRow>().Select(r=>r.Alias).ToArray();var destination=(group.SelectedItem as GroupOption)?.Id;var token=operation!.Token;
            await plan.VerifyAsync(token);await vault.EditCatalogAsync(expected,d=>plan.Apply(d,selected,destination,token),token);
        },error,Valid);
    }
}
