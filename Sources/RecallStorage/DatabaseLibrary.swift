import Darwin
import SQLCipher

public enum DatabaseLibrary {
    public static func endProcessBeforeItsShutdown() -> Bool {
        guard Database.sqlCipherStartStatus == SQLITE_OK else { return false }
        return atexit { _exit(EXIT_SUCCESS) } == 0
    }
}
