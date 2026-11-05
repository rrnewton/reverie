//! The private straddler selector validates before any admitted
//! owner exists: malformed input is a plain returned error in the
//! caller's hands, never a terminal-after-teardown path. One
//! serialized fork-child test owns the single witness page and the
//! process environment for its whole run.

reverie_liteinst::declare_legacy_scoped_tool_allocator!();

use std::sync::atomic::AtomicPtr;
use std::sync::atomic::Ordering;

static CONFIG_DROP_WITNESS: AtomicPtr<u64> = AtomicPtr::new(core::ptr::null_mut());

/// Stands in for a caller-owned generic Config: its Drop marks the
/// shared cell, proving whether teardown ran in the fork child.
#[derive(Clone, Debug, Default, serde::Deserialize, serde::Serialize)]
struct WitnessConfig {
    marker: u64,
}

impl Drop for WitnessConfig {
    fn drop(&mut self) {
        let page = CONFIG_DROP_WITNESS.load(Ordering::SeqCst);
        if !page.is_null() {
            unsafe { page.write_volatile(7) };
        }
    }
}

#[test]
fn straddler_selector_validates_before_any_ownership() {
    let page = unsafe {
        libc::mmap(
            core::ptr::null_mut(),
            4096,
            libc::PROT_READ | libc::PROT_WRITE,
            libc::MAP_SHARED | libc::MAP_ANONYMOUS,
            -1,
            0,
        )
    };
    assert_ne!(page, libc::MAP_FAILED);
    let page = page.cast::<u64>();
    unsafe { page.write_volatile(0) };
    // Prove the witness mechanism, then publish it to the child.
    CONFIG_DROP_WITNESS.store(page, Ordering::SeqCst);
    drop(WitnessConfig { marker: 0 });
    assert_eq!(unsafe { page.read_volatile() }, 7, "witness must trip");
    unsafe { page.write_volatile(0) };

    let pid = unsafe { libc::fork() };
    assert!(pid >= 0);
    if pid == 0 {
        // The caller sequence validation enforces: validate first.
        // On the malformed value nothing admitted has been built, so
        // nothing can tear down; the error simply returns here.
        // SAFETY: fork child is single-threaded before any other work.
        unsafe {
            std::env::set_var(reverie_liteinst::STRADDLER_STALENESS_TICKS_ENV, "banana");
        }
        let refused = match reverie_liteinst::validate_straddler_selector() {
            Err(error) => {
                error.kind() == std::io::ErrorKind::InvalidInput
                    && error.to_string()
                        == "REVERIE_LITEINST_STRADDLER_STALENESS_TICKS must be a nonzero \
                            decimal TSC-tick count"
            }
            Ok(_) => false,
        };
        if !refused {
            unsafe { libc::_exit(44) };
        }
        // The same entry then accepts calibrated and unset values.
        // SAFETY: still the single-threaded fork child.
        unsafe {
            std::env::set_var(reverie_liteinst::STRADDLER_STALENESS_TICKS_ENV, "17000");
        }
        if reverie_liteinst::validate_straddler_selector().is_err() {
            unsafe { libc::_exit(45) };
        }
        // SAFETY: still the single-threaded fork child.
        unsafe {
            std::env::remove_var(reverie_liteinst::STRADDLER_STALENESS_TICKS_ENV);
        }
        if reverie_liteinst::validate_straddler_selector().is_err() {
            unsafe { libc::_exit(46) };
        }
        // Caller-side teardown after a plain return is ordinary and
        // observable; nothing was handed over or adopted above.
        drop(WitnessConfig { marker: 73 });
        unsafe { libc::_exit(42) };
    }
    let mut status = 0;
    assert_eq!(unsafe { libc::waitpid(pid, &mut status, 0) }, pid);
    let witnessed = unsafe { page.read_volatile() };
    // Retire the pointer before unmapping its backing page.
    CONFIG_DROP_WITNESS.store(core::ptr::null_mut(), Ordering::SeqCst);
    assert_eq!(unsafe { libc::munmap(page.cast(), 4096) }, 0);
    assert!(libc::WIFEXITED(status), "child status {status}");
    assert_eq!(libc::WEXITSTATUS(status), 42);
    assert_eq!(witnessed, 7, "only the caller's own post-return drop ran");
}
