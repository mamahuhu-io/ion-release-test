using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    internal async Task<int> CheckPage()
    {
        int checks=0;string last="start";Exception? failure=null;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;last=name;}
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(20);while(!ready()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(30);}if(!ready())throw new Exception("UI condition timed out after "+last);}
        static void Click(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
        void Select(Func<SSHCatalogEntry,bool> match){list.SelectedItems.Clear();list.SelectedItems.Add(list.Items.OfType<SSHConnectionRow>().Single(r=>match(r.Entry)));}
        await Wait(()=>list.IsLoaded&&list.Items.Count>=3);Check(list.Items.OfType<SSHConnectionRow>().Count(r=>r.Entry.Alias=="A2")==2,"same alias remains separate by source");
        list.ScrollIntoView(list.Items.OfType<SSHConnectionRow>().First(r=>r.Entry.Title=="中文服务器"));await Wait(()=>Find<TextBlock>(list).Any(t=>t.Text.Contains("中文服务器")));Check(true,"real row template renders Unicode name");
        Select(r=>!r.Managed&&r.Alias=="A2");Check(connectButton.IsEnabled&&!editButton.IsEnabled&&!organizeButton.IsEnabled&&!moveButton.IsEnabled&&details.Text.Contains("config"),"external read-only selection exposes source without vault editing");
        query.Text="中文 linux";Check(list.Items.Count==1,"query immediately filters display name and tags");query.Text="";category.SelectedIndex=1;Check(list.Items.Count==1,"favorite category applies");category.SelectedIndex=2;Check(list.Items.Count==1,"recent category applies");category.SelectedIndex=0;
        DialogObserver=d=>d.Opened+=async(_,_)=>{try
        {
            await Wait(()=>Find<Button>(d).Any(b=>b.Name=="PrimaryButton"));TextBox Field(string name)=>Find<TextBox>(d).Single(t=>t.Header as string==name);
            Field("Alias").Text="created";Field("Hostname").Text="created.invalid";Field("Port").Text="bad";Find<ComboBox>(d).Single(c=>c.Header as string=="Authentication").SelectedIndex=1;Find<CheckBox>(d).Single(c=>Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(c)=="Save login password in vault").IsChecked=true;await Wait(()=>Find<PasswordBox>(d).Any(p=>p.Visibility==Visibility.Visible));var secret=Find<PasswordBox>(d).First(p=>p.Visibility==Visibility.Visible);secret.Password="PUBLIC-NEW-PASSWORD";await Task.Delay(30);Check(secret.Password=="PUBLIC-NEW-PASSWORD","grouped form preserves typed credential");await Wait(()=>Find<TextBox>(d).Any(t=>t.Header as string=="Port"));await Wait(()=>!d.IsPrimaryButtonEnabled&&Find<TextBlock>(d).Any(t=>t.Text.Contains("Port must")||t.Text.Contains("端口须")));Check(ReferenceEquals(activeDialog,d)&&Field("Alias").Text=="created","validation failure retains initiating form and fields");Field("Port").Text="22";await Wait(()=>d.IsPrimaryButtonEnabled);Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));
        }catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        Click(newButton);await Wait(()=>!Busy&&list.Items.OfType<SSHConnectionRow>().Any(r=>r.Entry.Alias=="created"));Check((await vault.SnapshotAsync()).Hosts.Single(h=>h.Connection.Alias=="created").Password=="PUBLIC-NEW-PASSWORD","form saves captured UI values through background vault transaction");
        bool discardObserved=false;DialogObserver=d=>d.Opened+=async(_,_)=>{try{await Wait(()=>Find<Button>(d).Any(b=>b.Name=="CloseButton"&&b.Content as string==d.CloseButtonText));var field=Find<TextBox>(d).Single(t=>t.Header as string=="Alias");field.Text="unsaved";if(native!=null)CloseWindow();else Click(Find<Button>(d).First(b=>b.Name=="CloseButton"&&b.Content as string==d.CloseButtonText));await Wait(()=>d.SecondaryButtonText.Length>0);Check(ReferenceEquals(activeDialog,d)&&field.Text=="unsaved","cancel asks for explicit discard and preserves draft");discardObserved=true;await Wait(()=>Find<Button>(d).Any(b=>b.Name=="SecondaryButton"&&b.Visibility==Visibility.Visible));Click(Find<Button>(d).First(b=>b.Name=="SecondaryButton"));}catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        Click(newButton);await Wait(()=>discardObserved&&!Busy);Check(!(await vault.CatalogAsync()).Entries.Any(r=>r.Alias=="unsaved"),"discard creates no host");
        checks+=await CheckImport();
        Select(r=>r.Managed&&r.Alias=="created");PasswordBox? captured=null;DialogObserver=d=>d.Opened+=async(_,_)=>{try{await Wait(()=>Find<ComboBox>(d).Any(c=>c.Header as string=="Authentication"));Find<ComboBox>(d).Single(c=>c.Header as string=="Authentication").SelectedIndex=1;await Wait(()=>Find<PasswordBox>(d).Any());captured=Find<PasswordBox>(d).First(p=>p.Visibility==Visibility.Visible);captured.Password="PUBLIC-DISCARDED";await vault.LockAsync();}catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        Click(editButton);await Wait(()=>!vault.IsUnlocked&&activeDialog==null);Check(captured?.Password==""&&list.Items.OfType<SSHConnectionRow>().All(r=>!r.Entry.Managed)&&groups.Items.Count==2,"lock clears credentials and private group/host rows");
        Select(r=>r.Alias=="A2"&&!r.Managed);Check(connectButton.IsEnabled,"external connection remains usable while vault locked");Click(connectButton);return checks;
    }
}
public partial class App
{
    async Task SSHConnectionsAcceptance()
    {
        SSHConnectionsPage? manager=null;
        try
        {
            await Task.Delay(500);UILanguage.Current="en-US";EnsureVault();await vault!.CreateAsync("PUBLIC-UX3-UI-PASSWORD");await vault.EditAsync(d=>{d.AddGroup("PUBLIC group");var id=d.GroupChoices.Single().Id.ToString();d.Upsert(new(){Connection=new(){Alias="A2",Hostname="vault.invalid"}},"中文服务器",id,"linux",true);d.MarkConnected("A2");d.Upsert(new(){Connection=new(){Alias="plain",Hostname="plain.invalid"}});});
            string home=Path.Combine(paths.Data,"external-home"),file=Path.Combine(home,".ssh","config");Directory.CreateDirectory(Path.GetDirectoryName(file)!);File.WriteAllText(file,"Host A2\n HostName external.invalid\n PreferredAuthentications password\n");
            manager=new(root.XamlRoot,root.RequestedTheme,vault,WinRT.Interop.WindowNative.GetWindowHandle(window),home,Path.Combine(paths.Data,"no-system-config"));dialogOpen=true;
            var shown=manager.ShowAsync(d=>PresentServicePage(d,close=>manager.ClosePage=close,()=>manager.Busy,manager.Cancel));int checks=await manager.CheckPage();var result=await shown;if(result?.Target is not{Managed:false,Alias:"A2"})throw new Exception("Source selection changed");paths.Log("ux3-acceptance",new{passed=true,checks=checks+1});dialogOpen=false;closeApproved=true;window.Close();
        }
        catch(Exception ex){paths.Log("ux3-acceptance",new{passed=false,error=ex.ToString()});manager?.Cancel();dialogOpen=false;closeApproved=true;window.Close();}
    }
}
