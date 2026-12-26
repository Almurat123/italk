// IT-1222-SOLO (apps/iOS/PhoneControl.swift). Built inside the pinned
// FlightContext module. Only read the foreground PID the owner authorized.
// Return labels and geometry, never text field values or remote subtrees.
#[no_mangle]
pub unsafe extern "C" fn italk_controls(
    ctx: *mut FlightContext, expected: i64
) -> *mut c_char {
    let Some(ctx) = (unsafe { ctx.as_ref() }) else { return error("closed") };
    let result = with_room(|| {
        let mut locked = ctx.0.try_lock().map_err(|_| "busy".to_owned())?;
        let state = &mut *locked;
        let way = state.way.as_ref().ok_or("closed")?;
        if way.stop.raised() || expected <= 0 { return Err("cancelled".into()) }
        let device = unsafe { &*(way.device as *const RRDevice) };
        let ax = state.ax.as_ref().ok_or("closed")?;
        let read = async {
            let front = ax.frontmost_app_within(Duration::from_millis(600)).await.ok()?;
            if front.pid != expected { return None }
            let (nodes, cutoff) = ax.walk_report(front, 420, Duration::from_millis(2350), 0).await.ok()?;
            if cutoff.is_some() || way.stop.raised() { return None }
            let mut rows = Vec::new();
            for n in nodes {
                if !n.visible { continue }
                if n.object.as_ref()?.pid != expected || n.remote || matches!(n.xc_type, 5|7|8|50)
                    || n.traits & (1 << 34) != 0 { return None }
                if n.traits & (1 << 23 | 1 << 5) != 0 { continue }
                let Some((x,y,w,h)) = n.frame else { continue };
                if ![x,y,w,h].iter().all(|a| a.is_finite()) || w <= 0. || h <= 0. { continue }
                let kind = match n.xc_type {
                    9|10|14|16|17 => "button", 40 => "switch", 42 => "link", 75 => "cell",
                    26|32|46 => "scrollView", 48 => "label", 45 => "searchField",
                    49 => "textField", 52 => "textView",
                    _ if n.traits & 1 != 0 => "button",
                    _ if n.traits & 2 != 0 => "link",
                    _ if n.traits & 64 != 0 => "label",
                    _ => continue,
                };
                let label = if matches!(kind,"textField"|"textView"|"searchField") { "" } else { &n.label };
                if n.identifier.len() > 256 || label.len() > 512 { return None }
                let blank = if n.focused && matches!(n.xc_type, 45|49|52) {
                    let node=n.object.clone()?;
                    if node.pid!=expected {return None}
                    let (one,_) = ax.walk_report_attrs(node,1,Duration::from_millis(450),0,
                        &[ictl_ax::tree::attr::VALUE as i64]).await.ok()?;
                    one.first().is_some_and(|v| v.verified_blank)
                } else {false};
                rows.push(format!(r#"{{"kind":"{kind}","label":{},"id":{},"x":{x},"y":{y},"w":{w},"h":{h},"blank":{blank},"enabled":{},"focused":{},"selected":{}}}"#,
                    quoted(label), quoted(&n.identifier), n.enabled, n.focused, n.selected));
            }
            if rows.is_empty() || ax.frontmost_app_within(Duration::from_millis(600)).await.ok()?.pid != expected { return None }
            Some(format!("[{}]", rows.join(",")))
        };
        device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_secs(4), read).await.ok().flatten().ok_or_else(|| "unavailable".to_owned())
        })
    });
    match result { Ok(s) => c_string(s), Err(_) => error("unavailable") }
}
