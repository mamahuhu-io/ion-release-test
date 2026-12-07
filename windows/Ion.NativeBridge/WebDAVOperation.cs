using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

namespace Ion.NativeBridge;

public sealed record DAVAction(uint Kind, uint Method, uint Flags, uint RetryAfterSeconds,
    ulong RequestId, ulong Deadline, ulong ResponseLimit, string Url, string[][] Headers,
    ReadOnlyMemory<byte> Body, byte[] Revision, string ErrorCode);
public sealed record DAVResponse(uint Status, uint TransportError, string[][] Headers, ReadOnlyMemory<byte> Body, IDisposable? Owner = null);

public sealed class WebDAVABIException(uint code) : InvalidOperationException($"WebDAV ABI error {code}")
{
    public uint Code { get; } = code;
}

/// Caller serializes all methods on one operation. No borrowed C pointers escape.
public sealed class WebDAVOperation : IDisposable
{
    const uint ABI = 2;
    const string Library = "ion-webdav";
    readonly Handle handle;
    readonly uint kind;
    public static ulong Now => (ulong)Environment.TickCount64;

    [StructLayout(LayoutKind.Sequential)] struct Bytes { public nint Data; public ulong Length; }
    [StructLayout(LayoutKind.Sequential)] struct Range { public ulong Offset, Length; }
    [StructLayout(LayoutKind.Sequential)] struct Options
    {
        public uint Size, Version, Kind, Reserved;
        public Bytes Target, Ciphertext, Revision;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Nonce;
        public ulong Started;
    }
    [StructLayout(LayoutKind.Sequential)] struct ActionNative
    {
        public uint Size, Version, Kind, Method, Flags, RetryAfter;
        public ulong Id, Deadline, Limit;
        public Range Url, Headers, Body, Revision, Error;
    }
    [StructLayout(LayoutKind.Sequential)] struct ResponseNative
    {
        public uint Size, Version, Status, TransportError;
        public ulong Id, Now;
        public Bytes Headers, Body;
    }
    sealed class Handle : SafeHandleZeroOrMinusOneIsInvalid
    {
        long pressure;
        public Handle(nint value, long bytes) : base(true) { SetHandle(value); Account(bytes); }
        public void Account(long bytes)
        {
            if (bytes <= pressure) return;
            GC.AddMemoryPressure(bytes - pressure);
            pressure = bytes;
        }
        protected override bool ReleaseHandle()
        {
            Destroy(handle);
            if (pressure > 0) GC.RemoveMemoryPressure(pressure);
            return true;
        }
    }
    sealed class Pin : IDisposable
    {
        readonly GCHandle pinned;
        public Bytes View { get; }
        public Pin(byte[] value, int? length = null)
        {
            if (length is < 0 || length > value.Length) throw new ArgumentOutOfRangeException(nameof(length));
            pinned = GCHandle.Alloc(value, GCHandleType.Pinned);
            View = new Bytes { Data = pinned.AddrOfPinnedObject(), Length = (ulong)(length ?? value.Length) };
        }
        public void Dispose() => pinned.Free();
    }
    [DllImport(Library, EntryPoint = "ion_dav_abi_version", CallingConvention = CallingConvention.Cdecl)] static extern uint Version();
    [DllImport(Library, EntryPoint = "ion_dav_create", CallingConvention = CallingConvention.Cdecl)] static extern uint Create(ref Options options, out nint operation);
    [DllImport(Library, EntryPoint = "ion_dav_target_info", CallingConvention = CallingConvention.Cdecl)] static extern uint TargetInfoNative(Handle operation, nint storage, ulong capacity, out ulong baseLength);
    [DllImport(Library, EntryPoint = "ion_dav_next", CallingConvention = CallingConvention.Cdecl)] static extern uint NextNative(Handle operation, ulong now, ref ActionNative action, nint storage, ulong capacity, out ulong required);
    [DllImport(Library, EntryPoint = "ion_dav_supply", CallingConvention = CallingConvention.Cdecl)] static extern uint SupplyNative(Handle operation, ref ResponseNative response);
    [DllImport(Library, EntryPoint = "ion_dav_cancel", CallingConvention = CallingConvention.Cdecl)] static extern uint CancelNative(Handle operation);
    [DllImport(Library, EntryPoint = "ion_dav_destroy", CallingConvention = CallingConvention.Cdecl)] static extern void Destroy(nint operation);

    public WebDAVOperation(uint kind, byte[] target, byte[]? ciphertext = null, byte[]? revision = null)
    {
        if (IntPtr.Size != 8 || Marshal.SizeOf<Options>() != 104 || Marshal.SizeOf<ActionNative>() != 128 ||
            Marshal.SizeOf<ResponseNative>() != 64 || Version() != ABI) throw new InvalidOperationException("WebDAV ABI mismatch");
        using var config = new Pin(target);
        using var data = new Pin(ciphertext ?? []);
        using var token = new Pin(revision ?? []);
        var options = new Options { Size = 104, Version = ABI, Kind = kind, Target = config.View,
            Ciphertext = data.View, Revision = token.View, Nonce = RandomNumberGenerator.GetBytes(32), Started = Now };
        Check(Create(ref options, out var pointer));
        this.kind = kind;
        handle = new Handle(pointer, ciphertext?.LongLength ?? 0);
    }

    public (string BaseUrl, string Binding) TargetInfo()
    {
        const int bindingLength = 64;
        uint query = TargetInfoNative(handle, 0, 0, out ulong baseLength);
        if (query != 2) Check(query);
        if (baseLength is 0 or > 256 * 1024) throw new InvalidDataException("Invalid DAV base URL size");
        int split = checked((int)baseLength);
        var bytes = new byte[split + bindingLength];
        using var pin = new Pin(bytes);
        Check(TargetInfoNative(handle, pin.View.Data, (ulong)bytes.Length, out ulong writtenBaseLength));
        if (writtenBaseLength != baseLength) throw new InvalidDataException("DAV base URL size changed");
        return (Encoding.ASCII.GetString(bytes, 0, split), Encoding.ASCII.GetString(bytes, split, bindingLength));
    }
    public DAVAction Next()
    {
        var action = new ActionNative { Size = 128, Version = ABI };
        var query = NextNative(handle, Now, ref action, 0, 0, out var size);
        if (query != 0 && query != 2) Check(query);
        if (size > 34 * 1024 * 1024) throw new InvalidDataException("Invalid DAV action size");
        var storage = GC.AllocateUninitializedArray<byte>(checked((int)size));
        using var pin = new Pin(storage);
        Check(NextNative(handle, Now, ref action, pin.View.Data, size, out var used));
        ReadOnlyMemory<byte> View(Range range)
        {
            if (range.Offset > used || range.Length > used - range.Offset) throw new InvalidDataException("Invalid DAV range");
            return storage.AsMemory(checked((int)range.Offset), checked((int)range.Length));
        }
        string Text(Range range) => new UTF8Encoding(false, true).GetString(View(range).Span);
        var headers = View(action.Headers);
        return new DAVAction(action.Kind, action.Method, action.Flags, action.RetryAfter, action.Id, action.Deadline,
            action.Limit, Text(action.Url), headers.Length == 0 ? [] : JsonSerializer.Deserialize<string[][]>(headers.Span)!,
            View(action.Body), View(action.Revision).ToArray(), Text(action.Error));
    }
    public unsafe void Supply(ulong id, DAVResponse response)
    {
        using var headers = new Pin(JsonSerializer.SerializeToUtf8Bytes(response.Headers));
        using var body = response.Body.Pin();
        var native = new ResponseNative { Size = 64, Version = ABI, Id = id, Now = Now,
            Status = response.Status, TransportError = response.TransportError, Headers = headers.View,
            Body = new Bytes { Data = (nint)body.Pointer, Length = (ulong)response.Body.Length } };
        // FETCH retains a copy of the large response in Zig until destroy.
        if (kind == 2) handle.Account(response.Body.Length);
        var result = SupplyNative(handle, ref native);
        if (result != 5) Check(result); // elapsed deadline: next returns the terminal outcome
    }
    public void Cancel() => Check(CancelNative(handle));
    public void Dispose() => handle.Dispose();
    static void Check(uint code) { if (code != 0) throw new WebDAVABIException(code); }
}
