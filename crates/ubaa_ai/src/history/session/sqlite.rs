//! 所有操作在调用方的 SQLite 快照内同步完成，返回已就绪的 Future，不跨 await 持有连接。
use rig_memory::{AsyncStore, LogWriteError, check_log_name, check_name};
use rusqlite::{Connection, OptionalExtension, params};
use std::{future::ready, io};

pub(super) struct TurnStore<'a> {
    conn: &'a Connection,
    turn: i64,
}

fn unavailable(_: rusqlite::Error) -> io::Error {
    io::Error::other("本地对话读写失败")
}

impl<'a> TurnStore<'a> {
    pub(super) fn new(conn: &'a Connection, turn: i64) -> Self {
        Self { conn, turn }
    }

    fn read(&self, name: &str, file: bool) -> io::Result<Vec<u8>> {
        if file {
            check_name(name)?;
        } else {
            check_log_name(name)?;
        }
        self.conn
            .prepare_cached("SELECT bytes FROM rig_context WHERE turn=?1 AND file=?2 AND name=?3")
            .map_err(unavailable)?
            .query_row(params![self.turn, file, name], |r| r.get(0))
            .optional()
            .map_err(unavailable)?
            .ok_or_else(|| io::ErrorKind::NotFound.into())
    }

    fn write_log(
        &self,
        name: &str,
        len: u64,
        bytes: &[u8],
        append: bool,
    ) -> Result<(), LogWriteError> {
        check_log_name(name)?;
        let len = i64::try_from(len).map_err(|_| LogWriteError::Changed)?;
        // 新日志的预期长度只能是零；既有日志的长度比较与写入是同一条 SQL。
        let changed = self
            .conn
            .prepare_cached(
                "INSERT INTO rig_context(turn,file,name,bytes)
            SELECT ?1,0,?2,?3 WHERE ?4=0 OR EXISTS (
              SELECT 1 FROM rig_context WHERE turn=?1 AND file=0 AND name=?2)
            ON CONFLICT(turn,file,name) DO UPDATE SET bytes=CASE WHEN ?5
              THEN CAST(bytes || excluded.bytes AS BLOB) ELSE excluded.bytes END
            WHERE length(bytes)=?4",
            )
            .map_err(unavailable)?
            .execute(params![self.turn, name, bytes, len, append])
            .map_err(unavailable)?;
        if changed == 1 {
            Ok(())
        } else {
            Err(LogWriteError::Changed)
        }
    }

    fn write_file(&self, name: &str, bytes: &[u8]) -> io::Result<()> {
        check_name(name)?;
        self.conn
            .execute(
                "INSERT INTO rig_context(turn,file,name,bytes) VALUES(?1,1,?2,?3)
            ON CONFLICT(turn,file,name) DO UPDATE SET bytes=excluded.bytes",
                params![self.turn, name, bytes],
            )
            .map_err(unavailable)?;
        Ok(())
    }
}

impl AsyncStore for TurnStore<'_> {
    fn read_log_async(&self, name: &str) -> impl Future<Output = io::Result<Vec<u8>>> + Send {
        ready(self.read(name, false))
    }
    fn append_log_async(
        &self,
        name: &str,
        len: u64,
        bytes: &[u8],
    ) -> impl Future<Output = Result<(), LogWriteError>> + Send {
        ready(self.write_log(name, len, bytes, true))
    }
    fn replace_log_async(
        &self,
        name: &str,
        len: u64,
        bytes: &[u8],
    ) -> impl Future<Output = Result<(), LogWriteError>> + Send {
        ready(self.write_log(name, len, bytes, false))
    }
    fn read_file_async(&self, name: &str) -> impl Future<Output = io::Result<Vec<u8>>> + Send {
        ready(self.read(name, true))
    }
    fn write_file_async(
        &self,
        name: &str,
        bytes: &[u8],
    ) -> impl Future<Output = io::Result<()>> + Send {
        ready(self.write_file(name, bytes))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn sqlite_keeps_the_rig_async_store_contract_across_connections() {
        let root = ubaa_test_support::test_temp_dir("ubaa_rig_sqlite").unwrap();
        let path = root.join("sessions.sqlite");
        let a = Connection::open(&path).unwrap();
        let b = Connection::open(path).unwrap();
        a.execute_batch(
            "CREATE TABLE turns(seq INTEGER PRIMARY KEY); INSERT INTO turns VALUES(1);",
        )
        .unwrap();
        super::super::init(&a).unwrap();
        rig_memory::conformance::check_store(&TurnStore::new(&a, 1), &TurnStore::new(&b, 1))
            .await
            .unwrap();
    }
}
