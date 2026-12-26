import Darwin
import Foundation

public enum DiskUsage {
    /// Реально занятое место. По символическим ссылкам не ходит, жёсткие ссылки считает один раз.
    public static func size(of url: URL) -> Int64 {
        guard let cPath = strdup(url.path) else { return 0 }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(stream) }
        var total: Int64 = 0
        var linked = Set<UInt64>()
        while let entry = fts_read(stream) {
            let info = Int32(entry.pointee.fts_info)
            guard info != FTS_DP, info != FTS_NS, info != FTS_ERR, info != FTS_DNR,
                  let st = entry.pointee.fts_statp else { continue }
            if info != FTS_D, st.pointee.st_nlink > 1,
               !linked.insert(UInt64(st.pointee.st_ino)).inserted { continue }
            total += Int64(st.pointee.st_blocks) * 512
        }
        return total
    }
}
