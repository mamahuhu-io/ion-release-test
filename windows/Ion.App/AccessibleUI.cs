using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;

namespace Ion.App;

static class AccessibleUI
{
    internal static void Prepare(DependencyObject node)
    {
        string? label=node switch
        {
            TextBox t=>t.Header as string,
            PasswordBox p=>p.Header as string,
            ComboBox c=>c.Header as string,
            NumberBox n=>n.Header as string,
            Button b=>b.Content as string,
            CheckBox c=>c.Content as string,
            _=>null
        };
        if(!string.IsNullOrWhiteSpace(label))AutomationProperties.SetName(node,label);
        if(node is Button button && button.Content is string text && text.Length>26)
            button.Content=new TextBlock{Text=text,TextWrapping=TextWrapping.Wrap,MaxWidth=260};
        if(node is CheckBox check && check.Content is string checkText)
            check.Content=new TextBlock{Text=checkText,TextWrapping=TextWrapping.Wrap,MaxWidth=600};
        if(node is Panel panel)foreach(var child in panel.Children)Prepare(child);
        else if(node is Border border && border.Child is DependencyObject bordered)Prepare(bordered);
        else if(node is ContentControl content && content.Content is DependencyObject child)Prepare(child);
        else if(node is ScrollViewer scroll && scroll.Content is DependencyObject sc)Prepare(sc);
    }
    internal static async Task<ContentDialogResult> ShowAsync(ContentDialog dialog)
    {
        var root=dialog.XamlRoot;
        void Resize()
        {
            if(SSHFormPresentation.Applies(dialog)){SSHFormPresentation.Theme(dialog);SSHFormPresentation.Resize(dialog);return;}
            dialog.Resources["ContentDialogMinWidth"]=180d;
            dialog.Resources["ContentDialogMaxWidth"]=900d;
            if(dialog.Content is ContentControl{Tag:"ssh-host-editor",Content:Grid editorGrid}){editorGrid.Width=Math.Max(180,Math.Min(700,root.Size.Width-120));editorGrid.Height=Math.Max(160,Math.Min(560,root.Size.Height-200));}
            if(dialog.Content is Grid sectionGrid){bool editor=sectionGrid.Tag as string=="ssh-host-editor";sectionGrid.Width=Math.Max(180,Math.Min(editor?700:760,root.Size.Width-120));sectionGrid.Height=Math.Max(160,Math.Min(editor?560:double.PositiveInfinity,root.Size.Height-200));}
            if(dialog.Content is TabView pivot){pivot.Width=Math.Max(180,Math.Min(760,root.Size.Width-120));pivot.Height=Math.Max(160,root.Size.Height-200);}
            if(dialog.Content is ScrollViewer scroll)
            {
                scroll.MaxHeight=Math.Max(120,root.Size.Height-180);
                if(scroll.Content is FrameworkElement body){body.MinWidth=0;body.Width=Math.Max(180,Math.Min(760,root.Size.Width-120));}
            }
        }
        void Changed(XamlRoot sender,XamlRootChangedEventArgs args)=>Resize();
        RoutedEventHandler loaded=(_,_)=>Resize();
        dialog.Loaded+=loaded;
        root.Changed+=Changed;
        try{Resize();Prepare(dialog);return await dialog.ShowAsync();}
        finally{root.Changed-=Changed;dialog.Loaded-=loaded;}
    }
    internal static void Status(TextBlock text,string name)
    {
        AutomationProperties.SetName(text,name+": "+text.Text);
        AutomationProperties.SetLiveSetting(text,AutomationLiveSetting.Polite);
        text.RegisterPropertyChangedCallback(TextBlock.TextProperty,(sender,_)=>
        {
            var status=(TextBlock)sender;
            AutomationProperties.SetName(status,name+": "+status.Text);
            FrameworkElementAutomationPeer.FromElement(status)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        });
    }
}
