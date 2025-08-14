const std = @import("std");
const net = std.net;
const READBUF = 1024;
const MAXREADSIZE = 1024 * 1024;

pub const Session = struct {
    conn: net.Stream,
    buf: std.ArrayList(u8),
    input: std.ArrayList([]u8),
    closed: bool = true,
    // 添加互斥锁以处理并发访问
    mutex: std.Thread.Mutex = .{},

    pub fn init(allocator: std.mem.Allocator, conn: net.Stream) !Session {
        const sess: Session = .{ .conn = conn, .buf = std.ArrayList(u8).init(allocator), .input = std.ArrayList([]u8).init(allocator), .closed = false };

        // // 正确添加初始元素
        // const initial_data = try allocator.dupe(u8, "GET / HTTP/1.1\n\n");
        // try sess.input.append(initial_data);

        return sess;
    }

    pub fn start(self: *Session) !void {
        // 启动读取协程
        _ = try std.Thread.spawn(.{}, Session.readwriteRoutine, .{self});
    }

    pub fn deinit(self: *Session) void {
        self.closed = true;
        self.conn.close();
        self.buf.deinit();

        // 释放input中的每个元素和列表本身
        for (self.input.items) |item| {
            self.input.allocator.free(item);
        }
        self.input.deinit();
    }

    pub fn write(self: *Session, buf: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.closed) {
            return error.ConnClosed;
        }

        // 复制数据并添加到输入队列
        const duped = try self.input.allocator.dupe(u8, buf);
        try self.input.append(duped);
    }

    pub fn read(self: *Session) ![]u8 {
        if (self.closed) {
            return error.ConnClosed;
        }

        // if (self.buf.items.len == 0) {
        //     return error.NoData;
        // }
        self.mutex.lock();
        const data = self.buf.items;
        self.buf.shrinkRetainingCapacity(0);
        self.mutex.unlock();
        return data;
    }

    pub fn readwriteRoutine(self: *@This()) !void {
        std.debug.print("enter readwrite routine!\n", .{});
        var buf: [READBUF]u8 = undefined;

        while (!self.closed) {
            const input_len = self.input.items.len;
            std.debug.print("input.items.len {}\n", .{input_len});

            if (input_len == 0) {
                std.time.sleep(1 * std.time.ns_per_s);
                continue;
            }

            // 取出第一个元素并从列表中移除
            const node = self.input.orderedRemove(0);

            // 写入数据
            _ = try self.conn.write(node);
            std.debug.print("write into socks: {s}\n", .{node});

            // 释放已发送的数据
            self.input.allocator.free(node);

            // 定义缓冲区
            var is_done = false;
            var count:usize = 0;
            while (!is_done) {
                count += 1;
                // 读取响应
                // todo 这里还是有问题，如果对方没有数据了，这里怎么让他退出呢？
                const n = self.conn.read(&buf) catch |err| {
                    std.log.err("Read error: {}", .{err});
                    is_done = true;
                    self.closed = true;
                    continue;
                };
                // 检查是否读取到完整数据
                if (n == 0) { //当读取到0字节时，说明数据已经读取完毕
                    std.debug.print("read {} * {} bytes data from remote.end\n", .{count, 0});
                    is_done = true; // 数据已读完，准备退出循环
                    // self.closed = true;
                    // break;
                }
                // 等待缓冲区有空间
                while (self.buf.items.len > MAXREADSIZE) {
                    std.time.sleep(10 * std.time.ns_per_s);
                }
                self.mutex.lock(); //加锁，确保边读边写
                try self.buf.appendSlice(buf[0..n]);
                self.mutex.unlock();
                std.debug.print("read {} * {} bytes data from remote\n", .{count, n});
            }
        }
    }
};
