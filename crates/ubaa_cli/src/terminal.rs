use std::io;

#[cfg(unix)]
mod platform {
    use rustix::termios::{self, LocalModes, OptionalActions, Termios};
    use std::io;
    pub type Mode = Termios;
    pub fn hide() -> io::Result<Mode> {
        let old = termios::tcgetattr(io::stdin())?;
        let mut hidden = old.clone();
        hidden
            .local_modes
            .remove(LocalModes::ECHO | LocalModes::ECHONL);
        set(&hidden)?;
        Ok(old)
    }
    pub fn set(mode: &Mode) -> io::Result<()> {
        Ok(termios::tcsetattr(io::stdin(), OptionalActions::Now, mode)?)
    }
}
#[cfg(windows)]
mod platform {
    use std::io;
    use winapi_util::{HandleRef, console};
    pub type Mode = u32;
    pub fn hide() -> io::Result<Mode> {
        const ENABLE_ECHO_INPUT: u32 = 0x0004;
        let old = console::mode(HandleRef::stdin())?;
        set(&(old & !ENABLE_ECHO_INPUT))?;
        Ok(old)
    }
    #[allow(clippy::trivially_copy_pass_by_ref)]
    pub fn set(mode: &Mode) -> io::Result<()> {
        console::set_mode(HandleRef::stdin(), *mode)
    }
}
pub(super) struct Echo(Option<platform::Mode>);
impl Echo {
    pub fn hide() -> io::Result<Self> {
        platform::hide().map(|mode| Self(Some(mode)))
    }
    pub fn restore(mut self) -> io::Result<()> {
        if let Some(mode) = self.0.as_ref() {
            platform::set(mode)?;
        }
        self.0 = None;
        Ok(())
    }
}
impl Drop for Echo {
    fn drop(&mut self) {
        if let Some(mode) = self.0.as_ref() {
            let _ = platform::set(mode);
        }
    }
}
