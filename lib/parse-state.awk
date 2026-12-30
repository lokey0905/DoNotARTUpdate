# Parse only explicitly supported dumpsys fields. Missing data is not false.
BEGIN {
    if (batch != "") {
        batch_size = split(batch, batch_members, ",")
        for (i = 1; i <= batch_size; i++) watch[batch_members[i]] = 1
    }
}
function boolean(v) { return v == "true" || v == "false" }
function numeric(v) { return v ~ /^[0-9]+$/ }
function art(v) { return v == "com.android.art" || v == "com.google.android.art" }
function fail(message) { error = message }
function field(key, value) {
    if (key in fields && fields[key] != value) fail("conflicting field " key)
    fields[key] = value
}
function parse_children(line,    start, chunk, close_at, part, value, n, ids, j, canonical) {
    if (child_list_open) {
        chunk = line
        # IndentingPrintWriter can wrap inside an ID, not just after a comma.
        sub(/^[ \t]*/, "", chunk)
    } else {
        start = index(line, "mChildSessionIds=")
        if (!start) return
        chunk = substr(line, start + length("mChildSessionIds="))
        if (substr(chunk, 1, 1) != "[") { fail("invalid child list " sid); return }
        chunk = substr(chunk, 2)
        child_list_open = 1
        child_list = ""
    }
    close_at = index(chunk, "]")
    part = close_at ? substr(chunk, 1, close_at - 1) : chunk
    if (part ~ /[^0-9, \t]/) {
        fail("invalid child list continuation " sid)
        child_list_open = 0; child_list = ""
        return
    }
    child_list = child_list part
    if (!close_at) return
    value = child_list
    child_list_open = 0; child_list = ""
    sub(/^[ \t]*/, "", value)
    sub(/[ \t]*$/, "", value)
    canonical = ""
    if (value != "") {
        n = split(value, ids, ",")
        for (j = 1; j <= n; j++) {
            sub(/^[ \t]*/, "", ids[j])
            sub(/[ \t]*$/, "", ids[j])
            if (!numeric(ids[j]) || member(canonical, ids[j])) {
                fail("invalid or duplicate child ID " sid)
                return
            }
            canonical = canonical (j == 1 ? "" : ",") ids[j]
        }
    }
    field("children", canonical)
}
function flush_session(    key) {
    if (sid == "") return
    if (child_list_open) fail("unterminated child list " sid)
    child_list_open = 0; child_list = ""
    if (sid in staged) fail("duplicate session " sid)
    staged[sid] = fields["staged"]
    pkg[sid] = fields["package"]
    parent[sid] = fields["parent"]
    applied[sid] = fields["applied"]
    failed[sid] = fields["failed"]
    ready[sid] = fields["ready"]
    destroyed[sid] = fields["destroyed"]
    committed[sid] = fields["committed"]
    multi[sid] = fields["multi"]
    children[sid] = fields["children"]
    flags[sid] = fields["flags"]
    orphan[sid] = in_orphans
    for (key in fields) delete fields[key]
    sid = ""
}
function flush_apex(    key) {
    if (art(apkg)) {
        key = section SUBSEP apkg
        if (key in versions) fail("duplicate ART APEX " section)
        versions[key] = aversion
        paths[key] = apath
        factory[key] = afactory
        active[key] = aactive
    }
    apkg = aversion = apath = afactory = aactive = ""
}
function terminal(id) {
    return applied[id] == "true" || failed[id] == "true" || destroyed[id] == "true"
}
function member(list, id) { return index("," list ",", "," id ",") != 0 }
function unnamed_draft(id,    p) {
    # A null optional package hint is valid before commit, not proof of non-ART.
    if (pkg[id] != "null" || committed[id] != "false" || ready[id] != "false") return 0
    p = parent[id]
    return p == "-1" || (p in staged && committed[p] == "false" && ready[p] == "false")
}
function apk_only(id,    digit) {
    # ART only ships as an APEX. PackageInstaller treats a session without
    # INSTALL_APEX (0x20000, fifth hex digit) as APKs, whatever its name is.
    if (flags[id] !~ /^0x[0-9a-f]+$/) return 0
    if (length(flags[id]) < 7) return 1
    digit = substr(flags[id], length(flags[id]) - 4, 1)
    return index("2367abef", digit) == 0
}
{
    sub(/\r$/, "")
    if ($0 ~ /^\*\*\* SERVICE .* DUMP TIMEOUT/ || $0 ~ /^Permission Denial:/ || $0 ~ /^Can't find service:/) {
        fail("PackageManager query failed or timed out")
        next
    }
    # A finalized or historical entry cannot authorize cancellation. During
    # read-back only, an explicit applied flag can disprove one. Android's
    # IndentingPrintWriter can wrap in the middle of the flag itself.
    if (batch != "") {
        if ($0 ~ /^[[:space:]]*((Active|Orphaned|Finalized|Historical) )?(Child )?Session [0-9]+:$/) {
            check_id = $NF
            sub(/:$/, "", check_id)
            checking = (check_id in watch)
            suffix = ""
        } else if ($0 ~ /install sessions:$/ || $0 ~ /APEX (session state|packages):$/) {
            checking = 0
        } else if (checking) {
            fragment = $0
            sub(/^[[:space:]]*/, "", fragment)
            fragment = suffix fragment
            if (fragment ~ /m(Staged)?SessionApplied=true/) batch_applied = 1
            suffix = substr(fragment, length(fragment) > 32 ? length(fragment) - 31 : 1)
        }
    }
    if ($0 ~ /^[[:space:]]*APEX session state:$/) {
        if (apex_seen) apex_unsafe = 1
        apex_sessions = 1; apex_seen = 1; next
    }
    if (apex_sessions && NF && $0 !~ /^[[:space:]]*(Active|Inactive|Factory) APEX packages:$/ &&
        !($1 == "Session" && $2 == "ID:" && numeric($3)) && $1 != "State:") apex_unsafe = 1
    if (apex_sessions && $1 == "Session" && $2 == "ID:") {
        apex_ids++
        apex_id = $3
        if (apex_id in watch) apex_pending[apex_id] = 1
    }
    if (apex_sessions && $1 == "State:") {
        apex_states++
        apex_state = $0
        sub(/^[[:space:]]*State:[[:space:]]*/, "", apex_state)
        if (apex_id in watch) {
            if (apex_state == "SUCCESS" || apex_state == "ACTIVATED") batch_applied = 1
            if (apex_state == "REVERTED" || apex_state == "ACTIVATION FAILED") delete apex_pending[apex_id]
        }
        if (apex_state != "SUCCESS" && apex_state != "REVERTED" && apex_state != "ACTIVATION FAILED") apex_unsafe = 1
    }
    if ($0 ~ /^[[:space:]]*Active install sessions:$/) {
        flush_apex()
        section = ""
        if (seen_sessions++) fail("duplicate active session section")
        in_sessions = 1
        next
    }
    if ($0 ~ /^[[:space:]]*Historical install sessions:$/) {
        flush_session()
        in_sessions = in_orphans = 0
        seen_end = 1
        next
    }
    if ($0 ~ /^[[:space:]]*Finalized install sessions:$/) {
        # Finalized trains are separate from active sessions on newer builds.
        flush_session()
        in_sessions = in_orphans = 0
        next
    }
    if ($0 ~ /^[[:space:]]*Orphaned install sessions:$/) {
        # Orphans cannot authorize a cancellation, even if the dump also
        # contains a matching parent. Only terminal orphans can be ignored.
        flush_session()
        if (!seen_sessions || seen_end || seen_orphans++) fail("unexpected orphaned session section")
        in_sessions = in_orphans = 1
        next
    }
    if (in_sessions && ($0 ~ /^[[:space:]]*(Active )?(Child )?Session [0-9]+:$/ ||
        (in_orphans && $0 ~ /^[[:space:]]*Orphaned Child Session [0-9]+:$/))) {
        flush_session()
        sid = $NF
        sub(/:$/, "", sid)
        next
    }
    if (in_sessions && sid == "" && NF) fail("unrecognized install session layout")
    if (in_sessions && sid != "") {
        for (i = 1; i <= NF; i++) {
            split($i, pair, "=")
            key = pair[1]; value = pair[2]
            if (key == "appPackageName") field("package", value)
            if (key == "params.isStaged") field("staged", value)
            if (key == "params.isMultiPackage") field("multi", value)
            if (key == "mParentSessionId") field("parent", value)
            if (key == "mCommitted") field("committed", value)
            if (key == "mDestroyed") field("destroyed", value)
            if (key == "mStagedSessionApplied" || key == "mSessionApplied") field("applied", value)
            if (key == "mStagedSessionFailed" || key == "mSessionFailed") field("failed", value)
            if (key == "mStagedSessionReady" || key == "mSessionReady") field("ready", value)
        }
        # A wrapped value has no trailing blank; never judge a truncated flag.
        if (match($0, /(^|[ \t])installFlags=0x[0-9a-f]+[ \t]/)) {
            value = substr($0, RSTART, RLENGTH)
            gsub(/^.*=|[ \t]+$/, "", value)
            field("flags", value)
        }
        parse_children($0)
    }
    if ($0 ~ /^[[:space:]]*(Active|Inactive|Factory) APEX packages:$/) {
        apex_sessions = 0
        flush_apex()
        section = $1
        next
    }
    if (section != "") {
        line = $0
        sub(/^[[:space:]]+/, "", line)
        sub(/[[:space:]]+$/, "", line)
        if (line ~ /^[a-zA-Z0-9_]+(\.[a-zA-Z0-9_]+)+$/) {
            flush_apex()
            apkg = line
        } else if (art(apkg)) {
            if ($1 == "Version:") aversion = $2
            if ($1 == "Path:") apath = $2
            if ($1 == "IsFactory:") afactory = $2
            if ($1 == "IsActive:") aactive = $2
            for (i = 1; i <= NF; i++) {
                split($i, pair, "=")
                if (pair[1] == "versionCode") aversion = pair[2]
                if (pair[1] == "sourceDir") apath = pair[2]
                if (pair[1] == "isFactory") afactory = pair[2]
                if (pair[1] == "isActive") aactive = pair[2]
            }
        }
        if ($0 ~ /^[^[:space:]]/ && line !~ /^[a-zA-Z0-9_]+(\.[a-zA-Z0-9_]+)+$/) {
            flush_apex()
            section = ""
        }
    }
}
END {
    flush_session()
    flush_apex()
    if (!seen_sessions || !seen_end) fail("incomplete install session dump")
    for (id in staged) {
        if (!boolean(staged[id])) { fail("unknown staged flag " id); continue }
        if (staged[id] != "true") continue
        if (!boolean(applied[id]) || !boolean(failed[id]) || !boolean(ready[id]) || !boolean(destroyed[id])) {
            fail("unknown session state " id); continue
        }
        if (terminal(id)) continue
        if (orphan[id]) { fail("unresolved orphaned session " id); continue }
        # Android can finalize only the parent; child state flags may stay false.
        if (parent[id] != "-1" && parent[id] in staged && staged[parent[id]] == "true" && terminal(parent[id])) continue
        if (!boolean(multi[id]) || !boolean(committed[id]) || !(parent[id] == "-1" || numeric(parent[id]))) {
            fail("unknown session topology " id); continue
        }
        root = (parent[id] == "-1" ? id : parent[id])
        groups[root] = 1
        if (multi[id] != "true" && (pkg[id] == "" || pkg[id] == "null")) {
            if (unnamed_draft(id)) { drafts++; unknown[root] = 1 }
            # OPPO's app updater commits staged APKs without a package hint.
            else if (pkg[id] != "null" || !apk_only(id)) fail("unresolved package " id)
        }
        # Drafts still block applied-ART restore and retain all topology checks.
        busy++
        if (parent[id] != "-1") {
            p = parent[id]
            if (!(p in staged) || staged[p] != "true" || terminal(p) || multi[p] != "true" || parent[p] != "-1" || !member(children[p], id))
                fail("broken parent-child link " id)
        }
        if (multi[id] == "true") {
            n = split(children[id], ids, ",")
            if (n == 0 || children[id] == "") fail("empty staged train " id)
            for (j = 1; j <= n; j++) {
                child = ids[j]
                if (!(child in staged) || staged[child] != "true" || parent[child] != id || terminal(child)) fail("missing train child " id)
            }
        }
        if (art(pkg[id])) roots[root] = 1
    }
    if (!only_sessions) {
        for (candidate in paths) {
            split(candidate, parts, SUBSEP)
            if (parts[1] == "Active") { selected = parts[2]; count++ }
        }
        if (count != 1) fail("missing or ambiguous active ART")
        a = "Active" SUBSEP selected
        f = "Factory" SUBSEP selected
        if (!numeric(versions[a]) || !numeric(versions[f]) || paths[a] !~ /^\// || paths[f] !~ /^\// || !boolean(factory[a]) || factory[f] != "true" || active[a] != "true")
            fail("incomplete ART active/factory metadata")
        if (factory[a] == "true" && versions[a] != versions[f]) fail("inconsistent factory ART version")
    }
    if (error != "") { print "ERROR|" error; exit 1 }
    if (!only_sessions) print "ART|" selected "|" versions[a] "|" versions[f] "|" factory[a] "|" paths[a] "|" paths[f]
    print "BUSY|" busy + 0
    print "DRAFTS|" drafts + 0
    print "APEXSAFE|" ((apex_seen && apex_ids == apex_states && !apex_unsafe) ? "true" : "false")
    # Count batches by root, not by child. An unnamed draft is neither
    # proof of ART nor evidence that the whole batch is unrelated to ART.
    for (id in groups) {
        if (id in roots) {
            items = (multi[id] == "true" ? split(children[id], ids, ",") : 1)
            print "PENDING|" id "|" ready[id] "|" committed[id] "|" items "|" children[id]
        } else if (!(id in unknown)) {
            other++
            if (ready[id] == "true") other_ready++
        }
    }
    print "OTHER|" other + 0 "|" other_ready + 0
    if (batch != "") {
        for (id in watch) {
            if (id in apex_pending) batch_live = 1
            if (id in staged && !terminal(id) && !(parent[id] in staged && terminal(parent[id]))) batch_live = 1
        }
        print "VERIFY|" (batch_applied ? "applied" : batch_live ? "live" : "gone")
    }
}
