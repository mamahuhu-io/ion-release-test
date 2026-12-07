using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;
namespace Ion.NativeBridge;

public sealed class SurfaceHandle : SafeHandleZeroOrMinusOneIsInvalid
{
    internal SurfaceHandle(ulong value) : base(true) => SetHandle((nint)value);
    protected override bool ReleaseHandle() => Native.Destroy((ulong)handle) == 0;
}
internal static class Native
{
    const string Dll = "ion-windows-core.dll";
    [DllImport(Dll, EntryPoint="ion_core_surface_create_config",CallingConvention=CallingConvention.Cdecl)] internal static extern int CreateConfig(uint cols,uint rows,uint bytes,out ulong handle);
    [DllImport(Dll, EntryPoint="ion_core_surface_cursor",CallingConvention=CallingConvention.Cdecl)] internal static extern int Cursor(SurfaceHandle h,uint style,uint blink);
    [DllImport(Dll, EntryPoint="ion_core_surface_events",CallingConvention=CallingConvention.Cdecl)] internal static extern int Events(SurfaceHandle h,byte[] bytes,nuint capacity,out nuint size);
    [DllImport(Dll, EntryPoint="ion_core_surface_reply",CallingConvention=CallingConvention.Cdecl)] internal static extern int Reply(SurfaceHandle h,byte[] bytes,nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_surface_external", CallingConvention = CallingConvention.Cdecl)] internal static extern int External(SurfaceHandle h);
    [DllImport(Dll, EntryPoint = "ion_core_surface_output", CallingConvention = CallingConvention.Cdecl)] internal static extern int Output(SurfaceHandle h, byte[] bytes, nuint capacity, out nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_surface_create", CallingConvention = CallingConvention.Cdecl)] internal static extern int Create(uint cols, uint rows, out ulong handle);
    [DllImport(Dll, EntryPoint = "ion_core_surface_destroy", CallingConvention = CallingConvention.Cdecl)] internal static extern int Destroy(ulong handle);
    [DllImport(Dll, EntryPoint = "ion_core_surface_colors", CallingConvention = CallingConvention.Cdecl)] internal static extern int Colors(SurfaceHandle h, uint fg, uint bg);
    [DllImport(Dll, EntryPoint = "ion_core_surface_theme", CallingConvention = CallingConvention.Cdecl)] internal static extern int Theme(SurfaceHandle h,ref TerminalThemeV1 theme);
    [DllImport(Dll, EntryPoint = "ion_core_surface_resize", CallingConvention = CallingConvention.Cdecl)] internal static extern int Resize(SurfaceHandle h, uint cols, uint rows);
    [DllImport(Dll, EntryPoint = "ion_core_surface_frame", CallingConvention = CallingConvention.Cdecl)] internal static extern int Frame(SurfaceHandle h, byte[] bytes, nuint capacity, out nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_surface_metadata", CallingConvention = CallingConvention.Cdecl)] internal static extern int Metadata(SurfaceHandle h, byte[] bytes, nuint capacity, out nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_surface_revision", CallingConvention = CallingConvention.Cdecl)] internal static extern int Revision(SurfaceHandle h, out ulong revision);
    [DllImport(Dll, EntryPoint = "ion_core_surface_feed", CallingConvention = CallingConvention.Cdecl)] internal static extern int Feed(SurfaceHandle h, byte[] bytes, nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_session_start", CallingConvention = CallingConvention.Cdecl)] internal static extern int Start(SurfaceHandle h, byte[] bytes, nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_surface_input", CallingConvention = CallingConvention.Cdecl)] internal static extern int Input(SurfaceHandle h, byte[] bytes, nuint size);
    [DllImport(Dll, EntryPoint = "ion_core_surface_scroll", CallingConvention = CallingConvention.Cdecl)] internal static extern int Scroll(SurfaceHandle h, int rows);
    [DllImport(Dll, EntryPoint = "ion_core_session_poll", CallingConvention = CallingConvention.Cdecl)] internal static extern int Poll(SurfaceHandle h, out SessionState state);
    [DllImport(Dll, EntryPoint = "ion_core_session_contains_process", CallingConvention = CallingConvention.Cdecl)] internal static extern int ContainsProcess(SurfaceHandle h, nint process, out uint member);
}
[StructLayout(LayoutKind.Sequential)] public struct TerminalThemeV1
{
    public uint Size,Version,Foreground,Background,CursorBackground,CursorForeground,SelectionBackground,SelectionForeground;
    [MarshalAs(UnmanagedType.ByValArray,SizeConst=16)] public uint[] Palette;
    public static TerminalThemeV1 Create(uint foreground,uint background,uint cursorBackground,uint cursorForeground,uint selectionBackground,uint selectionForeground,uint[] palette)=>new(){Size=96,Version=1,Foreground=foreground,Background=background,CursorBackground=cursorBackground,CursorForeground=cursorForeground,SelectionBackground=selectionBackground,SelectionForeground=selectionForeground,Palette=(uint[])palette.Clone()};
}
[StructLayout(LayoutKind.Sequential)] public struct SessionState { public uint Running, ExitCode, IoError, OutputDone; }
public sealed record TerminalMetadata(string Title = "", string Pwd = "", string Job = "", bool CommandRunning = false, bool Integrated = false,ulong Bells=0,ulong Commands=0,long CommandDurationMs=0);
public sealed class Frame
{
    public int Cols { get; set; }
    public int Rows { get; set; }
    public uint Background { get; set; }
    public uint? CursorColor {get;set;}
    public int CursorX { get; set; }
    public int CursorY { get; set; }
    public string CursorStyle {get;set;}="block";
    public bool CursorBlink {get;set;}
    public bool CursorVisible { get; set; }
    public Cell[] Cells { get; set; } = [];
}
public sealed class Cell
{
    public int X { get; set; }
    public int Y { get; set; }
    public uint Width { get; set; }
    public uint Fg { get; set; }
    public uint Bg { get; set; }
    public uint Flags { get; set; }
    public string Text { get; set; } = "";
}
public sealed class Terminal : IDisposable
{
    readonly SurfaceHandle handle;
    readonly byte[] outboundBuffer = new byte[65536];
    readonly byte[] metadataBuffer = new byte[128 * 1024];
    byte[] frameBuffer = new byte[512 * 1024];
    static readonly JsonSerializerOptions json = new() { PropertyNameCaseInsensitive = true };
    public Terminal(uint cols = 80, uint rows = 24,uint scrollbackBytes=1000) { Check(Native.CreateConfig(cols, rows,scrollbackBytes, out ulong h)); handle = new(h); }
    public static void Check(int rc) { if (rc != 0) throw new InvalidOperationException($"Ion native status {rc}"); }
    public void Start(string executable, string[] argv, string? cwd = null, IReadOnlyDictionary<string,string>? environment = null) { var env=environment?.Select(e=>new {name=e.Key,value=e.Value}).ToArray()??[]; var bytes = JsonSerializer.SerializeToUtf8Bytes(new { executable, argv, cwd, env }); Check(Native.Start(handle, bytes, (nuint)bytes.Length)); }
    public void Colors(uint fg, uint bg) => Check(Native.Colors(handle, fg, bg));
    public void Theme(TerminalThemeV1 value)=>Check(Native.Theme(handle,ref value));
    public void Feed(string text) => Feed(Encoding.UTF8.GetBytes(text));
    public void Feed(byte[] bytes) => Check(Native.Feed(handle, bytes, (nuint)bytes.Length));
    public void External() => Check(Native.External(handle));
    public byte[] DrainOutput() { Check(Native.Output(handle, outboundBuffer, (nuint)outboundBuffer.Length, out var n)); return n == 0 ? [] : outboundBuffer.AsSpan(0,(int)n).ToArray(); }
    public bool Input(object input) { var bytes = JsonSerializer.SerializeToUtf8Bytes(input); int rc = Native.Input(handle, bytes, (nuint)bytes.Length); if (rc == 8) return false; Check(rc); return true; }
    public void Resize(uint cols, uint rows) => Check(Native.Resize(handle, cols, rows));
    public TerminalMetadata Metadata() { Check(Native.Metadata(handle, metadataBuffer, (nuint)metadataBuffer.Length, out var n)); return JsonSerializer.Deserialize<TerminalMetadata>(metadataBuffer.AsSpan(0, (int)n), json) ?? new(); }
    public void Cursor(string style,bool blink)=>Check(Native.Cursor(handle,style=="bar"?1u:style=="underline"?2u:0u,blink?1u:0u));
    public string[] DrainEvents(){Check(Native.Events(handle,metadataBuffer,(nuint)metadataBuffer.Length,out var n));return JsonSerializer.Deserialize<string[]>(metadataBuffer.AsSpan(0,(int)n))??[];}
    public void Reply(byte[] value)=>Check(Native.Reply(handle,value,(nuint)value.Length));
    public ulong Revision() { Check(Native.Revision(handle, out ulong value)); return value; }
    public void Scroll(int rows) => Check(Native.Scroll(handle, rows));
    public SessionState Poll() { Check(Native.Poll(handle, out var state)); return state; }
    public bool ContainsProcess(nint process) { Check(Native.ContainsProcess(handle,process,out var member));return member!=0; }
    public Frame ReadFrame()
    {
        for (int i = 0; i < 5; i++)
        {
            int rc = Native.Frame(handle, frameBuffer, (nuint)frameBuffer.Length, out nuint size);
            if (rc == 4) { if (size > 32 * 1024 * 1024) throw new InvalidOperationException("Frame exceeds 32 MiB"); frameBuffer = new byte[checked((int)size + 4096)]; continue; }
            Check(rc); return JsonSerializer.Deserialize<Frame>(frameBuffer.AsSpan(0, (int)size), json) ?? throw new InvalidOperationException("Empty frame");
        }
        throw new InvalidOperationException("Frame changed too rapidly");
    }
    public void Dispose() => handle.Dispose();
}
public static class Renderer
{
    [StructLayout(LayoutKind.Sequential)] public struct DrawCell { public uint X, Y, Width, Fg, Bg, Flags, Offset, Length; }
    const string Dll = "ion-windows-renderer.dll";
    [DllImport(Dll, EntryPoint = "ion_renderer_content_inset", CallingConvention = CallingConvention.Cdecl)] static extern float ContentInsetNative();
    public static readonly double ContentInset=ContentInsetNative();
    [DllImport(Dll, EntryPoint = "ion_renderer_create", CallingConvention = CallingConvention.Cdecl)] public static extern int Create(IntPtr panel, out IntPtr renderer);
    [DllImport(Dll, EntryPoint = "ion_renderer_configure", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)] public static extern int Configure(IntPtr renderer, string font, float size, float cellWidth, float cellHeight, uint cursor);
    [DllImport(Dll, EntryPoint = "ion_renderer_resize", CallingConvention = CallingConvention.Cdecl)] public static extern int Resize(IntPtr renderer, float width, float height, float scale);
    [DllImport(Dll, EntryPoint = "ion_renderer_draw", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)] static extern int DrawNative(IntPtr r, DrawCell[] cells, uint count, string text, uint textLen, uint background, int cursorX, int cursorY);
    [DllImport(Dll, EntryPoint = "ion_renderer_draw_theme", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)] static extern int DrawThemeNative(IntPtr r, DrawCell[] cells,uint count,string text,uint textLen,uint background,int cursorX,int cursorY,uint cursorBackground,uint cursorForeground);
    [DllImport(Dll, EntryPoint = "ion_renderer_destroy", CallingConvention = CallingConvention.Cdecl)] public static extern void Destroy(IntPtr renderer);
    [DllImport(Dll,EntryPoint="ion_renderer_cursor_style",CallingConvention=CallingConvention.Cdecl)] static extern void CursorStyleNative(IntPtr r,uint style);
    [DllImport(Dll,EntryPoint="ion_renderer_fonts",CallingConvention=CallingConvention.Cdecl,CharSet=CharSet.Unicode)] static extern int FontsNative(StringBuilder buffer,uint capacity);
    public static string[] Fonts(){var buffer=new StringBuilder(65536);Marshal.ThrowExceptionForHR(FontsNative(buffer,(uint)buffer.Capacity));return buffer.ToString().Split('\n',StringSplitOptions.RemoveEmptyEntries).Distinct().OrderBy(n=>n).ToArray();}
    public static void Draw(IntPtr renderer, Frame frame, int start = -1, int end = -1, bool focused = true,TerminalThemeV1? theme=null)
    {
        CursorStyleNative(renderer,frame.CursorStyle=="bar"?1u:frame.CursorStyle=="underline"?2u:frame.CursorStyle=="block_hollow"?3u:0u);
        var cells = new DrawCell[frame.Cells.Length]; var text = new StringBuilder();
        int lo = Math.Min(start, end), hi = Math.Max(start, end);
        for (int i = 0; i < cells.Length; i++)
        {
            var c = frame.Cells[i]; int index = c.Y * frame.Cols + c.X; bool selected = start >= 0 && end >= 0 && index + (int)c.Width - 1 >= lo && index <= hi;
            cells[i] = new() { X = (uint)c.X, Y = (uint)c.Y, Width = c.Width, Fg = selected ? theme?.SelectionForeground??0xffffff : c.Fg, Bg = selected ? theme?.SelectionBackground??0x345779 : c.Bg, Flags = c.Flags, Offset = (uint)text.Length, Length = (uint)c.Text.Length }; text.Append(c.Text);
        }
        string value = text.ToString();int x=frame.CursorVisible && focused?frame.CursorX:-1,y=frame.CursorVisible && focused?frame.CursorY:-1;
        int result=theme is {} t?DrawThemeNative(renderer,cells,(uint)cells.Length,value,(uint)value.Length,frame.Background,x,y,frame.CursorColor??t.CursorBackground,t.CursorForeground):DrawNative(renderer,cells,(uint)cells.Length,value,(uint)value.Length,frame.Background,x,y);Marshal.ThrowExceptionForHR(result,new IntPtr(-1));
    }
}
