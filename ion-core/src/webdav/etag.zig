//! WebDAV validator syntax, compatible with the existing Apple/Windows policy.
//! Acceptance is NOT proof of safe conditional writes: the protocol probe must
//! separately establish that the service enforces conditions. Never normalize
//! accepted bytes: servers must receive exactly their original validator.
const std = @import("std");

pub const maximum_bytes = 4096;
pub const Error = error{Unsupported};

pub fn validate(value: ?[]const u8) Error![]const u8 {
    const tag = value orelse return error.Unsupported;
    if (tag.len < 2 or tag.len > maximum_bytes) return error.Unsupported;

    switch (tag.len) {
        32, 40, 64, 128 => {
            for (tag) |byte| {
                if (!std.ascii.isHex(byte)) break;
            } else return tag;
        },
        else => {},
    }

    // Canonical unpadded encoding of 16 bytes: 22 alphabet characters, with
    // four unused bits in the final sextet. Existing clients accept both
    // alphabets (including mixed spellings), preserving the original spelling.
    if (tag.len == 22) {
        for (tag) |byte| {
            if (!(std.ascii.isAlphanumeric(byte) or byte == '+' or byte == '/' or
                byte == '-' or byte == '_')) break;
        } else {
            if (std.mem.indexOfScalar(u8, "AQgw", tag[21]) != null) return tag;
        }
    }

    if (tag[0] != '"' or tag[tag.len - 1] != '"') return error.Unsupported;
    for (tag[1 .. tag.len - 1]) |byte| {
        if (!(byte == 33 or (byte >= 35 and byte <= 126))) return error.Unsupported;
    }
    return tag;
}

test "validators are borrowed verbatim, never normalized" {
    const original = "aB09aB09aB09aB09aB09aB09aB09aB09";
    const accepted = try validate(original);
    try std.testing.expect(accepted.ptr == original.ptr);
    try std.testing.expectEqualStrings(original, accepted);
}

test "invalid binary input cannot enter a conditional header" {
    try std.testing.expectError(error.Unsupported, validate(&.{ '"', 0xff, '"' }));
    try std.testing.expectError(error.Unsupported, validate(&.{ '"', 0, '"' }));
}
