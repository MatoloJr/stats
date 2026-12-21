//! Stats for Windows: a light floating system monitor that warns before
//! memory or storage runs out, names the program responsible, and offers a
//! one-click fix.

#![windows_subsystem = "windows"]

mod win;

use std::ptr::null_mut;

use windows_sys::Win32::Foundation::{GetLastError, ERROR_ALREADY_EXISTS};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Threading::CreateMutexW;
use windows_sys::Win32::UI::HiDpi::{SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2};
use windows_sys::Win32::UI::WindowsAndMessaging::*;

use win::app::{self, MAIN_CLASS, WM_APP_SHOW_DASH};
use win::util::{log, wide};

/// `module+offset` for a code address, e.g. `user32.dll+0x24a82`: stable across
/// runs (unlike the raw address), and resolvable with the build's PDB.
unsafe fn describe(addr: usize) -> String {
    use windows_sys::Win32::System::LibraryLoader::{
        GetModuleFileNameW, GetModuleHandleExW, GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
        GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
    };
    let mut module = std::ptr::null_mut();
    let flags = GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT;
    if GetModuleHandleExW(flags, addr as *const u16, &mut module) == 0 {
        return format!("{addr:#x}");
    }
    let mut buf = [0u16; 260];
    let len = GetModuleFileNameW(module, buf.as_mut_ptr(), buf.len() as u32) as usize;
    let path = String::from_utf16_lossy(&buf[..len]);
    let name = path.rsplit(['\\', '/']).next().unwrap_or("?").to_string();
    format!("{name}+{:#x}", addr.wrapping_sub(module as usize))
}

/// Writes serious native faults to the log, with the call stack, before
/// Windows ends the process, so a crash report says where it happened.
/// (First-chance handler: it only records, it never handles.)
unsafe extern "system" fn log_fault(
    info: *mut windows_sys::Win32::System::Diagnostics::Debug::EXCEPTION_POINTERS,
) -> i32 {
    use windows_sys::Win32::System::Diagnostics::Debug::RtlCaptureStackBackTrace;
    const CONTINUE_SEARCH: i32 = 0;
    let Some(record) = info.as_ref().and_then(|i| i.ExceptionRecord.as_ref()) else { return CONTINUE_SEARCH };
    let code = record.ExceptionCode as u32;
    // Access violation, stack overflow, illegal instruction, fast-fail.
    if matches!(code, 0xC000_0005 | 0xC000_00FD | 0xC000_001D | 0xC000_0409) {
        let at = record.ExceptionAddress as usize;
        let detail = if code == 0xC000_0005 && record.NumberParameters >= 2 {
            let kind = match record.ExceptionInformation[0] {
                0 => "read",
                1 => "write",
                _ => "execute",
            };
            format!(" ({kind} of {:#x})", record.ExceptionInformation[1])
        } else {
            String::new()
        };
        log(&format!("fault {code:#x} at {}{detail}", describe(at)));
        // On a stack overflow there is no room left to walk the stack.
        if code != 0xC000_00FD {
            let mut frames = [std::ptr::null_mut(); 32];
            let n = RtlCaptureStackBackTrace(0, frames.len() as u32, frames.as_mut_ptr(), std::ptr::null_mut());
            let stack: Vec<String> = frames[..n as usize].iter().map(|f| describe(*f as usize)).collect();
            log(&format!("  stack: {}", stack.join(" < ")));
        }
    }
    CONTINUE_SEARCH
}

fn main() {
    std::panic::set_hook(Box::new(|info| log(&format!("panic: {info}"))));
    unsafe { windows_sys::Win32::System::Diagnostics::Debug::AddVectoredExceptionHandler(1, Some(log_fault)) };

    // One copy only. Starting it again opens the running copy's dashboard.
    let mutex_name = wide("Local\\StatsForWindows.SingleInstance");
    let mutex = unsafe { CreateMutexW(std::ptr::null(), 1, mutex_name.as_ptr()) };
    if mutex.is_null() || unsafe { GetLastError() } == ERROR_ALREADY_EXISTS {
        let class = wide(MAIN_CLASS);
        let existing = unsafe { FindWindowW(class.as_ptr(), std::ptr::null()) };
        if !existing.is_null() {
            unsafe { PostMessageW(existing, WM_APP_SHOW_DASH, 0, 0) };
        }
        return;
    }

    unsafe { SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
    let instance = unsafe { GetModuleHandleW(std::ptr::null()) };
    log(&format!("Stats {} starting", env!("CARGO_PKG_VERSION")));
    if let Err(e) = app::create(instance) {
        log(&format!("startup failed: {e}"));
        let text = wide(&format!("Stats could not start: {e}"));
        let title = wide("Stats");
        unsafe { MessageBoxW(null_mut(), text.as_ptr(), title.as_ptr(), MB_OK | MB_ICONERROR) };
        return;
    }

    let mut msg: MSG = unsafe { std::mem::zeroed() };
    while unsafe { GetMessageW(&mut msg, null_mut(), 0, 0) } > 0 {
        unsafe {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    log("Stats exited");
}
