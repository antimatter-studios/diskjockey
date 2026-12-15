# Validate a published capability table against SIBLING_PINS.txt and expand
# its cells into literal executor rows. Usage: awk -f this-file PINS TABLE
function reject(message) {
    print "FAIL  " message > "/dev/stderr"
    failed = 1
}

function operation(verb, input, args) {
    header = header "\t" verb
    inputs[++count] = input
    argv[count] = args
}

BEGIN {
    FS = OFS = "\t"
    driver_count = split("ext4 ntfs xfs btrfs bcachefs erofs squashfs", drivers, " ")
    for (i = 1; i <= driver_count; i++) required[drivers[i]] = 1

    header = "filesystem"
    operation("stat", "-", "stat\t/data.bin")
    operation("ls --recursive", "-", "ls\t--recursive\t/")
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
    print "tool", "fixture", "exit", "stdin", "argv..."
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
    if (NF != count + 1) reject(fs ": expected 12 capability cells")
    for (i = 1; i <= count; i++) {
        cell = $(i + 1)
        if (cell != "0@" release[fs] && cell != "3@" release[fs]) {
            reject(fs " / " columns[i + 1] ": expected 0@ or 3@ followed by the pinned release")
            continue
        }
        print "fs." fs, fs ".img", substr(cell, 1, 1), inputs[i], argv[i]
    }
}

END {
    for (i = 1; i <= driver_count; i++) {
        fs = drivers[i]
        if (!(fs in release)) reject("missing SIBLING_PINS.txt tag for " fs)
        if (!(fs in seen)) reject("missing filesystem row: " fs)
    }
    if (failed) exit 1
}
