use super::FLUTTER_RUST_BRIDGE_HANDLER as HANDLER;
use flutter_rust_bridge::{
    BaseCodec, DartAbi, Handler, SseCodec,
    for_generated::{FfiCallMode, TaskInfo, vec_from_leak_ptr},
};
use std::sync::{Mutex, mpsc};

fn assert_panic(bytes: &[u8]) {
    let message = b"bridge operation failed internally";
    assert_eq!(bytes[0], 3);
    assert_eq!(
        bytes[1..5],
        i32::try_from(message.len()).unwrap().to_ne_bytes()
    );
    assert_eq!(&bytes[5..], message);
}

pub(crate) fn sync_panic(task: impl FnOnce()) {
    let info = TaskInfo {
        port: None,
        mode: FfiCallMode::Sync,
        debug_name: "sync_panic",
    };
    let raw = HANDLER.wrap_sync::<SseCodec, _>(info, || {
        task();
        Ok(SseCodec::encode_close_stream())
    });
    let bytes = unsafe { vec_from_leak_ptr(raw.ptr, raw.len) };
    assert_panic(&bytes);
}

unsafe extern "C" {
    fn store_dart_post_cobject(post: unsafe extern "C" fn(i64, *mut DartAbi) -> bool);
}

static CHANNEL: Mutex<Option<mpsc::Sender<Vec<u8>>>> = Mutex::new(None);

unsafe extern "C" fn post(_: i64, message: *mut DartAbi) -> bool {
    let message = unsafe { &*message };
    if message.ty as i32 != 8 {
        return false;
    }
    let data = unsafe { message.value.as_external_typed_data };
    let bytes =
        unsafe { std::slice::from_raw_parts(data.data, data.length.cast_unsigned()) }.to_vec();
    unsafe { (data.callback)(std::ptr::null_mut(), data.peer) };
    if let Ok(mut channel) = CHANNEL.lock()
        && let Some(sender) = channel.take()
    {
        let _ = sender.send(bytes);
    }
    true
}

fn posted_panic(run: impl FnOnce(TaskInfo)) {
    static SERIAL: Mutex<()> = Mutex::new(());
    let _guard = SERIAL.lock().unwrap();
    let (sender, receiver) = mpsc::channel();
    *CHANNEL.lock().unwrap() = Some(sender);
    unsafe { store_dart_post_cobject(post) };
    run(TaskInfo {
        port: Some(1),
        mode: FfiCallMode::Normal,
        debug_name: "posted_panic",
    });
    assert_panic(&receiver.recv_timeout(crate::TEST_HANG_TIMEOUT).unwrap());
}

pub(crate) fn async_panic(task: impl Future<Output = ()> + Send + 'static) {
    posted_panic(|info| {
        HANDLER.wrap_async::<SseCodec, _, _, _>(info, || {
            move |_| async move {
                task.await;
                Ok(SseCodec::encode_close_stream())
            }
        });
    });
}

#[test]
fn 普通任务和准备阶段的异常只发送固定消息() {
    posted_panic(|info| {
        HANDLER.wrap_normal::<SseCodec, _, _>(info, || |_| panic!("普通任务私密内容"));
    });
    posted_panic(|info| {
        HANDLER.wrap_normal::<SseCodec, _, fn(_) -> _>(info, || panic!("准备阶段私密内容"));
    });
    posted_panic(|info| {
        HANDLER.wrap_async::<SseCodec, _, _, std::future::Ready<_>>(info, || {
            |_| panic!("异步任务构造私密内容")
        });
    });
}
