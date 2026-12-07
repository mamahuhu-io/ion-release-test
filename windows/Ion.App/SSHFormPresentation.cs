using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;

// Form dialogs share the terminal palette and leave the native caption area clear.
static class SSHFormPresentation
{
    internal const string UnlockTag="ssh-vault-unlock";
    internal static bool Applies(ContentDialog dialog)=>dialog.Content is FrameworkElement element&&element.Tag as string is "ssh-host-editor" or UnlockTag or "settings-confirm";
    internal static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject
    {
        if(node is T match)yield return match;
        for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;
    }
    internal static void Theme(ContentDialog dialog)
    {
        if(dialog.XamlRoot.Content is not FrameworkElement source)return;
        if(source is WorkbenchView workbench)source=workbench.Root;
        foreach(var pair in source.Resources)dialog.Resources[pair.Key]=pair.Value;
        if(source.Resources.TryGetValue("ApplicationPageBackgroundThemeBrush",out var background)&&background is Brush bg)
        {
            dialog.Background=bg;dialog.Resources["ContentDialogBackground"]=bg;dialog.Resources["ContentDialogTopOverlay"]=bg;
        }
        if(source.Resources.TryGetValue("TextFillColorPrimaryBrush",out var foreground)&&foreground is Brush fg)dialog.Foreground=fg;
    }
    internal static void Resize(ContentDialog dialog)
    {
        double width=Math.Max(120,dialog.XamlRoot.Size.Width-48),height=Math.Max(120,dialog.XamlRoot.Size.Height-96);
        dialog.Resources["ContentDialogMinWidth"]=Math.Min(320,width);
        dialog.Resources["ContentDialogMaxWidth"]=Math.Min(dialog.Content is FrameworkElement{Tag:UnlockTag or "settings-confirm"}?520:780,width);
        dialog.Resources["ContentDialogMaxHeight"]=height;
        // BackgroundElement is the WinUI template's complete frame, including title
        // and command row. Constraining only its content can cover caption buttons.
        if(Find<Border>(dialog).FirstOrDefault(e=>e.Name=="BackgroundElement") is{} frame)
        {frame.Margin=new Thickness(24,64,24,16);frame.MaxWidth=Math.Min(dialog.Content is FrameworkElement{Tag:UnlockTag or "settings-confirm"}?520:780,width);frame.MaxHeight=height;}
        if(dialog.Content is ContentControl{Tag:"ssh-host-editor",Content:Grid editor})
        {editor.Width=Math.Max(80,Math.Min(700,width-50));editor.Height=Math.Max(60,Math.Min(500,height-210));}
        else if(dialog.Content is FrameworkElement{Tag:UnlockTag or "settings-confirm"} body)
        {body.Width=Math.Max(80,Math.Min(440,width-50));body.MaxHeight=Math.Max(60,height-210);}
    }
    internal static void Unlock(ContentDialog dialog,PasswordBox password)
    {
        if(dialog.Content is FrameworkElement body)body.Tag=UnlockTag;
        dialog.DefaultButton=ContentDialogButton.Primary;
        dialog.IsPrimaryButtonEnabled=password.Password.Length>0;
        RoutedEventHandler changed=(_,_)=>dialog.IsPrimaryButtonEnabled=password.IsEnabled&&password.Password.Length>0;
        password.PasswordChanged+=changed;
        dialog.Closed+=(_,_)=>password.PasswordChanged-=changed;
        dialog.Opened+=(_,_)=>password.Focus(FocusState.Keyboard);
    }
}
