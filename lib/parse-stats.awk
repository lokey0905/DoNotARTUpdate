# One atomic snapshot: lifetime totals, all successful IDs for the current
# boot (deduplication), and the five most recently attempted batches.
BEGIN { FS = OFS = "|" }
function number(v) { return v ~ /^(0|[1-9][0-9]*)$/ }
function boot_id(v) { return v ~ /^[a-zA-Z0-9-]+$/ }
function timestamp(v) {
    return v ~ /^[0-9][0-9][0-9][0-9]-[01][0-9]-[0-3][0-9] [0-2][0-9]:[0-5][0-9]:[0-5][0-9] [+-][0-9][0-9][0-9][0-9]$/
}
function outcome(v) { return v ~ /^(verified|pending|query|changed|applied|rejected|still_live)$/ }
function success(id, time) {
    if (!number(id) || !timestamp(time) || id in seen) { bad = 1; return }
    seen[id] = time
    ok[++count] = id OFS time
    last_id = id
    last_time = time
}
function event(b, id, time, size, result) {
    if (!boot_id(b) || !number(id) || !timestamp(time) || !outcome(result) ||
        !(size == "?" || size ~ /^[1-9][0-9]*$/) || (b SUBSEP id) in listed) { bad = 1; return }
    listed[b,id] = 1
    if (b == saved_boot && ((id in seen) != (result == "verified"))) bad = 1
    if (result == "verified") {
        if (b == saved_boot && seen[id] != time) bad = 1
        visible_ok++
        visible_last = time
    }
    # A retry updates one row, not the success counters or the history size.
    if (mode == "update" && !adding && b == boot && id == target) return
    row[++rows] = b OFS id OFS time OFS size OFS result
}
NR == 1 {
    version = $1
    saved_boot = $2
    if (!boot_id(saved_boot)) bad = 1
    if (version == "v1" && NF == 2) next
    if (version != "v2" || NF != 6 || !number($3) || !number($5) || !number($6) ||
        $6 > 5 || $5 > $3 + 0 || ($3 == 0 ? $4 != "-" : !timestamp($4))) bad = 1
    total = $3
    last = $4 == "-" ? "" : $4
    expected_ok = $5
    expected_rows = $6
    next
}
version == "v1" {
    # v1 stored verified successes only; it never recorded batch sizes.
    if (NF != 2) bad = 1
    success($1, $2)
    event(saved_boot, $1, $2, "?", "verified")
    total = count
    last = last_time
    next
}
$1 == "ok" && NF == 3 && !read_rows { success($2, $3); next }
$1 == "event" && NF == 6 {
    read_rows++
    event($2, $3, $4, $5, $6)
    next
}
{ bad = 1 }
END {
    if ((!NR && !new_file) || !boot_id(boot) || bad) exit 1
    if (version == "v2" && (count + 0 != expected_ok || read_rows + 0 != expected_rows ||
        visible_ok > total + 0 || (visible_ok && visible_last != last) ||
        (count && last_time != last))) exit 1
    if (saved_boot != boot) { count = 0; last_time = last_id = "" }
    duplicate = (saved_boot == boot && target in seen)
    if (mode == "update") {
        if (duplicate) exit 3
        if (result == "verified") {
            if (saved_boot != boot) delete seen[target]
            success(target, stamp)
            total++
            last = stamp
        }
        adding = 1
        delete listed[boot,target]
        event(boot, target, stamp, items, result)
        if (bad) exit 1
        print "v2", boot, total + 0, (last == "" ? "-" : last), count + 0, (rows > 5 ? 5 : rows)
        for (i = 1; i <= count; i++) print "ok", ok[i]
        for (i = (rows > 5 ? rows - 4 : 1); i <= rows; i++) print "event", row[i]
    } else {
        print saved_boot, count + 0, last_time, last_id, duplicate + 0, total + 0, last
        if (mode == "detail") for (i = rows; i > 0 && i > rows - 5; i--) print row[i]
    }
}
