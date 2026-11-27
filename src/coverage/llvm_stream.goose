// Bounded byte stream over an LLVM export file; each load reopens and reads one chunk.
namespace coverage;

import src.platform.coverage_io;

enum StreamError {
    None,
    Open,
    ExportLimit
}
struct Stream {
    path: const u8[:],
    max_bytes: i64,
    chunk_bytes: i64,
    offset: i64 = 0,
    used: i64 = 0,
    position: i64 = 0,
    total: i64 = 0,
    last: u8 = 0,
    has_last: bool = false,
    exhausted: bool = false,
    failed: bool = false,
    error: StreamError = StreamError.None,
    chunk: u8[>..],
}

fn stream_load(stream: Stream&) -> bool {
    stream.chunk.clear();
    let count = coverage_io::read_chunk(stream.path, stream.offset, stream.chunk, stream.chunk_bytes);
    if count < 0 {
        stream.failed = true;
        stream.error = StreamError.Open;
        return false;
    }
    if count == 0 {
        stream.used = 0;
        stream.position = 0;
        stream.exhausted = true;
        return true;
    }
    if count > stream.max_bytes - stream.total {
        stream.failed = true;
        stream.error = StreamError.ExportLimit;
        return false;
    }
    stream.offset += count;
    stream.total += count;
    stream.used = count;
    stream.position = 0;
    return true;
}

fn stream_next(stream: Stream&) -> i32 {
    if stream.has_last {
        stream.has_last = false;
        return stream.last;
    }
    while true {
        if stream.position < stream.used {
            let value = stream.chunk[stream.position];
            stream.position += 1;
            return value;
        }
        if stream.exhausted {
            return -1;
        }
        if !stream_load(stream) {
            return -2;
        }
        if stream.used == 0 {
            return -1;
        }
    }
    return -1;
}

fn stream_unread(stream: Stream&, value: u8) {
    stream.last = value;
    stream.has_last = true;
}

fn stream_next_non_space(stream: Stream&) -> i32 {
    while true {
        let raw = stream_next(stream);
        if raw < 0 {
            return raw;
        }
        let value = raw as u8;
        if value == ' ' || value == '\n' || value == '\r' || value == '\t' {
            continue;
        }
        stream_unread(stream, value);
        return raw;
    }
    return -1;
}

fn stream_expect(stream: Stream&, expected: u8) -> bool {
    let raw = stream_next(stream);
    return raw >= 0 && raw as u8 == expected;
}
