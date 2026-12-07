using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    ContentDialog Form(string title,UIElement content,string primary)
    {
        var dialog=new ContentDialog{XamlRoot=page.XamlRoot,RequestedTheme=page.RequestedTheme,Title=title,Content=new ScrollViewer{Content=content,MaxWidth=600},PrimaryButtonText=primary,CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Close};
        dialog.KeyDown+=(_,_)=>vault.Touch();dialog.PointerPressed+=(_,_)=>vault.Touch();return dialog;
    }
    async Task FormAsync(ContentDialog dialog,Func<bool> dirty,Action clear,Func<Task> save,TextBlock error,Func<bool>? canSave=null)
    {
        if(activeDialog!=null||busy)return;bool allow=false,saving=false,applied=false;
        operation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);var closedSignal=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);dialog.Closed+=(_,_)=>closedSignal.TrySetResult();
        activeDialog=dialog;eraseDraft=()=>{allow=true;clear();};
        dialog.Closing+=(_,e)=>{if(saving){e.Cancel=true;operation?.Cancel();error.Text=L("正在取消，请等待操作收尾。","Cancelling; wait for the operation to finish.");return;}if(!allow&&dirty()){e.Cancel=true;dialog.SecondaryButtonText=L("放弃修改","Discard edits");error.Text=L("有未保存修改。可继续编辑、保存，或明确放弃后离开。","Unsaved changes. Continue editing, save, or explicitly discard before leaving.");}};
        dialog.SecondaryButtonClick+=(_,_)=>allow=true;
        dialog.PrimaryButtonClick+=async(_,e)=>
        {
            e.Cancel=true;if(saving||!vault.IsUnlocked||canSave?.Invoke()==false)return;var deferral=e.GetDeferral();saving=true;dialog.IsPrimaryButtonEnabled=false;if(dialog.Content is Control content)content.IsEnabled=false;dialog.IsSecondaryButtonEnabled=false;
            try{await save();applied=true;allow=true;clear();}catch(Exception ex){error.Text=ex is OperationCanceledException?L("保险库已锁定或操作取消；未应用此编辑。","Vault locked or operation cancelled; this edit was not applied."):ex.Message;}
            finally{saving=false;dialog.IsPrimaryButtonEnabled=canSave?.Invoke()!=false;if(dialog.Content is Control restoredContent)restoredContent.IsEnabled=true;dialog.IsSecondaryButtonEnabled=true;if(operation?.IsCancellationRequested==true){operation.Dispose();operation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);}deferral.Complete();if(allow)dialog.Hide();}
        };
        DialogObserver?.Invoke(dialog);AccessibleUI.Prepare(dialog);AccessibleUI.Status(error,L("编辑结果","Editor result"));
        try{await AccessibleUI.ShowAsync(dialog);await closedSignal.Task;}finally{allow=true;clear();eraseDraft=null;activeDialog=null;operation?.Dispose();operation=null;}
        busy=true;try{await Refresh();}finally{busy=false;Selection();}Report(applied?L("修改已保存。","Changes saved."):L("已取消，未保存此表单的修改。","Cancelled; this form was not saved."));
    }
    async Task ConfirmEdit(string title,string message,Action<SSHDocument> edit,SSHCatalogSnapshot expected,bool enabled=true)
    {
        var error=new TextBlock{TextWrapping=TextWrapping.Wrap};var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=message,TextWrapping=TextWrapping.Wrap});body.Children.Add(error);var dialog=Form(title,body,L("确认","Confirm"));dialog.IsPrimaryButtonEnabled=enabled;await FormAsync(dialog,()=>false,()=>{},()=>vault.EditCatalogAsync(expected,edit,operation!.Token),error);
    }
    MenuFlyout HostActions(SSHCatalogEntry row,SSHCatalogSnapshot expected)
    {
        var menu=new MenuFlyout();var rename=new MenuFlyoutItem{Text=L("重命名别名…","Rename alias…")};rename.Click+=async(_,_)=>await RenameAlias(row,expected);menu.Items.Add(rename);var delete=new MenuFlyoutItem{Text=L("删除主机…","Delete host…")};delete.Click+=async(_,_)=>await ConfirmEdit(L("删除主机","Delete host"),SFTPEntry.DisplayText(row.Alias)+" · "+SFTPEntry.DisplayText(row.Endpoint)+L("\n从保险库删除此主机配置及保存凭据。","\nRemove this host configuration and saved credentials from the vault."),d=>SSHHostEditing.Delete(d,row),expected);menu.Items.Add(delete);return menu;
    }
    async Task RenameAlias(SSHCatalogEntry row,SSHCatalogSnapshot expected)
    {
        var name=new TextBox{Header=L("新别名","New alias"),Text=row.Alias,MaxLength=256};var error=new TextBlock{TextWrapping=TextWrapping.Wrap};var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=L("重命名并更新保险库内引用此别名的跳板配置：","Rename and update vault jump references to: ")+SFTPEntry.DisplayText(row.Alias),TextWrapping=TextWrapping.Wrap});body.Children.Add(name);body.Children.Add(error);await FormAsync(Form(L("重命名别名","Rename alias"),body,L("重命名","Rename")),()=>name.Text!=row.Alias,()=>name.Text="",()=>{string value=name.Text.Trim();return vault.EditCatalogAsync(expected,d=>SSHHostEditing.Rename(d,row,value),operation!.Token);},error);
    }
    async Task MoveHosts()
    {
        var expected=snapshot;var targets=Selected;if(expected==null||targets.Length==0||Busy)return;
        var group=new ComboBox{Header=L("目标分组","Destination group"),HorizontalAlignment=HorizontalAlignment.Stretch};var options=new[]{new GroupOption(null,L("未分组","Ungrouped"))}.Concat(expected.Groups.Select(g=>new GroupOption(g.Id,GroupLabel(expected.Groups,g)))).ToArray();group.ItemsSource=options;group.SelectedIndex=0;
        var error=new TextBlock{TextWrapping=TextWrapping.Wrap};var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=global::Ion.Platform.UILanguage.F($"移动已选 {targets.Length} 台主机：",$"Move {targets.Length} selected hosts: ")+string.Join(", ",targets.Select(r=>SFTPEntry.DisplayText(r.Title))),TextWrapping=TextWrapping.Wrap});body.Children.Add(group);body.Children.Add(error);await FormAsync(Form(L("移动主机","Move hosts"),body,L("移动","Move")),()=>false,()=>{},()=>{var destination=(group.SelectedItem as GroupOption)?.Id;return vault.EditCatalogAsync(expected,d=>SSHHostEditing.Move(d,targets,destination),operation!.Token);},error);
    }
    async Task ManageGroups()
    {
        if(snapshot==null||Busy)return;bool again=true;Guid? selectedId=(groups.SelectedItem as GroupOption)?.Id;
        while(again&&!closed&&vault.IsUnlocked)
        {
            var expected=snapshot;if(expected==null||Busy)return;string request="";
            var choices=expected.Groups.Select(g=>new GroupOption(g.Id,GroupLabel(expected.Groups,g))).ToArray();var items=new ListView{ItemsSource=choices,SelectionMode=ListViewSelectionMode.Single,Height=240,HorizontalContentAlignment=HorizontalAlignment.Stretch};items.SelectedItem=choices.FirstOrDefault(g=>g.Id==selectedId);
            var panel=new StackPanel{Spacing=12};panel.Children.Add(new TextBlock{Text=L("选择分组进行编辑；路径表示父子关系。删除分组会保留其中的主机。","Choose a group to edit. Paths show hierarchy. Deleting a group retains its hosts."),TextWrapping=TextWrapping.Wrap});panel.Children.Add(items);var actions=new FlowPanel{Spacing=8};Button edit=new Button{Content=L("编辑所选…","Edit selected…")},remove=new Button{Content=L("删除所选…","Delete selected…")};Button create=new Button{Content=L("新建顶层分组…","New top-level group…")},child=new Button{Content=L("新建子分组…","New subgroup…")};foreach(var x in new[]{create,child,edit,remove})actions.Children.Add(x);panel.Children.Add(actions);
            var dialog=new ContentDialog{XamlRoot=page.XamlRoot,RequestedTheme=page.RequestedTheme,Title=L("管理分组","Manage groups"),Content=panel,CloseButtonText=L("完成","Done")};
            void Select(){selectedId=(items.SelectedItem as GroupOption)?.Id;edit.IsEnabled=remove.IsEnabled=child.IsEnabled=selectedId!=null;}items.SelectionChanged+=(_,_)=>Select();Select();
            void Choose(string value){request=value;dialog.Hide();}create.Click+=(_,_)=>Choose("new");child.Click+=(_,_)=>Choose("child");edit.Click+=(_,_)=>Choose("edit");remove.Click+=(_,_)=>Choose("delete");var dismissed=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);dialog.Closed+=(_,_)=>dismissed.TrySetResult();activeDialog=dialog;DialogObserver?.Invoke(dialog);try{await AccessibleUI.ShowAsync(dialog);await dismissed.Task;}finally{activeDialog=null;}
            if(!vault.IsUnlocked||closed)return;again=request.Length>0;if(!again)break;
            var selected=expected.Groups.FirstOrDefault(g=>g.Id==selectedId);
            if(request=="new"||request=="child")await GroupEditor(null,request=="child"?selectedId:null);
            else if(request=="edit"&&selected!=null)await GroupEditor(selected);
            else if(request=="delete"&&selected!=null){int hostCount=expected.Entries.Count(r=>r.GroupId==selected.Id),children=expected.Groups.Count(g=>g.ParentId==selected.Id);await ConfirmEdit(L("删除分组","Delete group"),SFTPEntry.DisplayText(selected.PathName)+global::Ion.Platform.UILanguage.F($"\n{hostCount} 台保险库主机、{children} 个子组。直接成员将移至父组；顶层成员变为未分组。外部主机附加分组也会迁移，主机配置和凭据保留。",$"\n{hostCount} vault hosts, {children} subgroups. Direct members move to the parent; top-level members become ungrouped. External organization moves too; configurations and credentials are retained."),d=>SSHHostEditing.DeleteGroup(d,selected.Id),expected);}
        }
    }
    async Task GroupEditor(SSHGroupChoice? original,Guid? defaultParent=null)
    {
        var expected=snapshot;if(expected==null||Busy)return;var name=new TextBox{Header=L("分组名称","Group name"),Text=original?.Name??"",MaxLength=200};var parent=new ComboBox{Header=L("上级分组","Parent group"),HorizontalAlignment=HorizontalAlignment.Stretch};var options=new[]{new GroupOption(null,L("顶层分组","Top level"))}.Concat(SSHHostEditing.AllowedParents(expected.Groups,original?.Id).Select(g=>new GroupOption(g.Id,GroupLabel(expected.Groups,g)))).ToArray();parent.ItemsSource=options;parent.SelectedItem=options.Single(o=>o.Id==(original?.ParentId??defaultParent));var error=new TextBlock{TextWrapping=TextWrapping.Wrap};var body=new StackPanel{Spacing=12};body.Children.Add(name);body.Children.Add(parent);body.Children.Add(error);await FormAsync(Form(original==null?L("新分组","New group"):L("编辑分组","Edit group"),body,L("保存","Save")),()=>name.Text!=(original?.Name??"")||(parent.SelectedItem as GroupOption)?.Id!=(original?.ParentId??defaultParent),()=>name.Text="",()=>{string title=name.Text.Trim();var destination=(parent.SelectedItem as GroupOption)?.Id;return vault.EditCatalogAsync(expected,d=>{if(original==null)d.AddGroup(title,destination?.ToString());else d.UpdateGroup(original.Id,title,destination);},operation!.Token);},error);
    }
}
