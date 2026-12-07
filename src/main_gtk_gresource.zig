// Keep the generator rooted at src/ so it can import shared product constants.
pub const main = @import("apprt/gtk/build/gresource.zig").main;
