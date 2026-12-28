import FasterSwiper_Log

public func emitSeverities() {
    Log.info("swift info message")
    Log.warning("swift warning message")
    Log.error("swift error message")
}

public func vlog(_ level: Int32) -> Int32 {
    var evalCount: Int32 = 0
    Log.vlog(level, {
        evalCount += 1
        return "swift vlog level \(level)"
    }())
    return evalCount
}

public func vlogIsOn(_ level: Int32) -> Bool {
    return Log.vlogIsOn(level)
}

public func emitFatal() {
    Log.fatal("swift fatal message")
}
