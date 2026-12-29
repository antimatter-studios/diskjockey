# Read SIBLING_PINS.txt and expand the standard operations into executor rows.
# Replay reads TABLE as the second input. Measurement emits rows without
# expected exits, then render reads successful row numbers and exits.
function reject(message) {
    print "FAIL  " message > "/dev/stderr"
    failed = 1
}

function operation(verb, input, args) {
    header = header "\t" verb
    inputs[++count] = input
    argv[count] = args
    ops[count] = verb
}

function applicable(fs, i) {
    if (ops[i] == "streams") return fs == "ntfs"
    if (fs == "erofs")
        return ops[i] == "stat" || ops[i] == "ls --recursive" || ops[i] == "xattr"
    return 1
}

function emit_operation(fs, op, status,    args) {
    args = (fs, op) in driver_argv ? driver_argv[fs, op] : argv[op]
    print "fs." fs, fs ".img", status, inputs[op], args
}

BEGIN {
    FS = OFS = "\t"
    driver_count = split("ext4 ntfs xfs btrfs bcachefs erofs squashfs", drivers, " ")
    for (i = 1; i <= driver_count; i++) required[drivers[i]] = 1

    header = "filesystem"
    operation("stat", "-", "stat\t/data.bin")
    operation("ls --recursive", "-", "ls\t--recursive\t/")
    # fs.bcachefs exposes recursive listing as the tree subcommand.
    driver_argv["bcachefs", count] = "tree\t/"
    operation("rm", "-", "rm\t/data.bin")
    operation("rmdir", "-", "rmdir\t/empty")
    operation("mv", "-", "mv\t/mv-src.txt\t/moved.txt")
    operation("ln", "-", "ln\t/link-target.txt\t/new-hardlink")
    operation("ln -s", "-", "ln\t-s\tdata.bin\t/new-symlink")
    operation("mkdir --parents", "-", "mkdir\t--parents\t/empty/new/child")
    operation("truncate", "-", "truncate\t/data.bin\t4096")
    operation("write --at", "payload.bin", "write\t--at\t1\t/data.bin")
    operation("xattr", "-", "xattr\t/data.bin\tuser.capability")
    operation("streams", "-", "streams\t/data.bin")
    split(header, columns, FS)
    if (mode != "render") print "tool", "fixture", "exit", "stdin", "argv..."
}

FILENAME == ARGV[1] {
    pin_fields = split($0, pin, /[[:space:]]+/)
    if (pin[1] !~ /^rust-fs-/) next
    fs = substr(pin[1], length("rust-fs-") + 1)
    if (!(fs in required)) next
    if (++pin_count[fs] != 1 || pin_fields != 2 || pin[2] !~ /^v[0-9]+\.[0-9]+\.[0-9]+$/)
        reject("invalid or duplicate SIBLING_PINS.txt tag for " fs)
    release[fs] = pin[2]
    next
}

mode == "render" {
    measured[$1] = $2
    next
}

FNR == 1 {
    if ($0 != header) reject("published matrix header must list all 12 capability verbs in order")
    next
}

{
    fs = $1
    if (!(fs in required)) {
        reject("unexpected filesystem: " fs)
        next
    }
    if (++seen[fs] != 1) reject("duplicate filesystem: " fs)
    if (NF != count + 1) reject(fs ": expected 12 matrix cells")
    for (i = 1; i <= count; i++) {
        cell = $(i + 1)
        if (!applicable(fs, i)) {
            if (cell != "-") reject(fs " / " columns[i + 1] ": must be -; the format does not support this capability")
            continue
        }
        if (cell != "0@" release[fs] && cell != "1@" release[fs] && cell != "2@" release[fs] && cell != "3@" release[fs]) {
            reject(fs " / " columns[i + 1] ": expected 0@, 1@, 2@ or 3@ followed by the pinned release")
            continue
        }
        emit_operation(fs, i, substr(cell, 1, 1))
    }
}

END {
    for (i = 1; i <= driver_count; i++) {
        fs = drivers[i]
        if (!(fs in release)) reject("missing SIBLING_PINS.txt tag for " fs)
        if (mode == "" && !(fs in seen)) reject("missing filesystem row: " fs)
    }
    if (failed) exit 1
    if (mode == "measure") {
        for (d = 1; d <= driver_count; d++) {
            fs = drivers[d]
            for (i = 1; i <= count; i++)
                if (applicable(fs, i)) emit_operation(fs, i, "?")
        }
    }
    if (mode == "render") {
        print header
        row = 1
        for (d = 1; d <= driver_count; d++) {
            fs = drivers[d]
            printf "%s", fs
            for (i = 1; i <= count; i++) {
                if (!applicable(fs, i)) { printf "\t-"; continue }
                row++
                printf "\t%s", (row in measured ? measured[row] "@" release[fs] : "")
            }
            printf "\n"
        }
    }
}
