//! The last bytes a receiver took, oldest first, for a report line (`SpiSlaveCounter`, `Ps2Device`).

use core::fmt;

/// How many bytes a window keeps.
pub const WINDOW_LEN: usize = 16;

/// The last WINDOW_LEN bytes, oldest first; zeros before that many have arrived. Prints as 32 hex digits.
#[derive(Clone, Copy)]
pub struct ByteWindow([u8; WINDOW_LEN]);

impl ByteWindow {
    pub const fn new() -> Self {
        Self([0; WINDOW_LEN])
    }

    /// Appends `byte`, dropping the oldest.
    pub fn push(&mut self, byte: u8) {
        self.0.copy_within(1.., 0);
        self.0[WINDOW_LEN - 1] = byte;
    }
}

impl fmt::Display for ByteWindow {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        for byte in self.0 {
            write!(formatter, "{:02x}", byte)?;
        }
        Ok(())
    }
}
