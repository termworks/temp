const std = @import("std");

pub const version = "0.1.0";

pub fn greeting() []const u8 {
    return "hello from {{kebab_name}}";
}

test "greeting names the package" {
    try std.testing.expectEqualStrings("hello from {{kebab_name}}", greeting());
}
