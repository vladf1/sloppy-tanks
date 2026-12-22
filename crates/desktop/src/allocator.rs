//! The page's allocator: the standard library's own, called rather than inlined.
//!
//! The crates built for speed took a copy of its `free` with its size checks at every
//! place that drops memory, over 100 KB of the page's Wasm.

use std::alloc::{GlobalAlloc, Layout, System};

struct Outlined;

#[global_allocator]
static ALLOCATOR: Outlined = Outlined;

// Safety: every call goes to the system allocator unchanged.
unsafe impl GlobalAlloc for Outlined {
    #[inline(never)]
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        unsafe { System.alloc(layout) }
    }

    #[inline(never)]
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        unsafe { System.alloc_zeroed(layout) }
    }

    #[inline(never)]
    unsafe fn dealloc(&self, memory: *mut u8, layout: Layout) {
        unsafe { System.dealloc(memory, layout) }
    }

    #[inline(never)]
    unsafe fn realloc(&self, memory: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        unsafe { System.realloc(memory, layout, size) }
    }
}
