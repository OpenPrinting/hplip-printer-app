#!/usr/bin/env bash
# Print test pages with a container image of the HPLIP Printer Application.
#
# Usage: test-container.sh <image>
#
# The pages go to a simulated network printer inside the container. Set
# CONTAINER_ENGINE=podman to use Podman instead of Docker.
set -euo pipefail

image=${1:?Usage: $0 <image>}
engine=${CONTAINER_ENGINE:-docker}
testpage=/usr/share/hplip-printer-app/testpage.pdf

fail() {
    echo "FAILED: $*" >&2
    exit 1
}

container=$("$engine" run -d --hostname hplip-test "$image" \
    -o server-port=8000 -o log-file=- server)

cleanup() {
    local status=$?
    if [ "$status" -ne 0 ]; then
        "$engine" logs "$container" 2>&1 | tail -n 50 >&2 || true
    fi
    "$engine" rm -f "$container" > /dev/null || true
}
trap cleanup EXIT

in_container() {
    "$engine" exec "$container" "$@"
}

app() {
    in_container hplip-printer-app "$@"
}

wait_for_server() {
    for _ in $(seq 30); do
        if app printers > /dev/null 2>&1; then
            return
        fi
        sleep 1
    done
    fail "the server did not start"
}

# Simulated printer: saves each job as /tmp/job-<number>
start_printer() {
    "$engine" exec -d "$container" python3 -c '
import itertools, socket
server = socket.create_server(("127.0.0.1", 9100))
for number in itertools.count(1):
    connection, _ = server.accept()
    with connection, open(f"/tmp/job-{number}", "wb") as job:
        while data := connection.recv(65536):
            job.write(data)
'
}

wait_for_server
start_printer

echo "Checking HPLIP's tools"
in_container hp-probe -h > /dev/null || fail "hp-probe does not start"

echo "Checking the driver list"
drivers=$(app drivers 2> /dev/null)
count=$(printf '%s\n' "$drivers" | wc -l | tr -d ' ')
echo "$count drivers"
[ "$count" -gt 3000 ] || fail "drivers are missing"

# print_page <job number> <queue> <driver> <text at the start of the output>
print_page() {
    local number=$1 queue=$2 driver=$3 expected=$4

    echo "Printing with $driver"
    app add -d "$queue" -v cups:socket://localhost:9100 -m "$driver" ||
        fail "could not add a queue with $driver"
    app submit -d "$queue" "$testpage" > /dev/null ||
        fail "could not submit a job to $queue"
    for _ in $(seq 60); do
        case $(app jobs -d "$queue") in
            *completed*)
                in_container python3 -c '
import sys
data = open(sys.argv[1], "rb").read()
print(len(data), "bytes")
sys.exit(len(data) < 10000 or sys.argv[2].encode() not in data[:200])
' "/tmp/job-$number" "$expected" || fail "wrong output from $driver"
                return
                ;;
            *aborted* | *canceled*)
                fail "the job was not printed"
                ;;
        esac
        sleep 1
    done
    fail "the job did not finish"
}

print_page 1 pcl hp--laserjet-4250--pcl-3-en '@PJL'
print_page 2 ps hp--laserjet-4250--postscript-en '%!PS-Adobe'
print_page 3 inkjet hp--deskjet-3630--en '@PJL'

echo "Checking the queues after a restart"
"$engine" restart "$container" > /dev/null
wait_for_server
queues=$(app printers)
for queue in pcl ps inkjet; do
    grep -qx "$queue" <<< "$queues" || fail "queue $queue is lost"
done

echo "All tests passed"
