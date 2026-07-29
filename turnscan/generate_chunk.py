#!/usr/bin/env python3
import argparse
import ipaddress
import os
from pathlib import Path


def read_plan(path):
    values = {}
    if not path.exists():
        return values
    for line in path.read_text(encoding="utf-8").splitlines():
        key, sep, value = line.partition("=")
        if sep:
            values[key.strip()] = value.strip()
    return values


def read_networks(path):
    networks = []
    with path.open(encoding="utf-8-sig") as source:
        for line in source:
            value = line.strip()
            if value and not value.startswith("#"):
                networks.append(ipaddress.ip_network(value, strict=False))
    if not networks:
        raise SystemExit("no CIDR entries found")
    versions = {network.version for network in networks}
    if len(versions) != 1:
        raise SystemExit("mixed IPv4 and IPv6 inputs are not supported")
    return list(ipaddress.collapse_addresses(networks))


def first_pending_index(done_dir, expected):
    completed = set()
    for path in done_dir.glob("targets_*.done"):
        try:
            completed.add(int(path.name[8:-5]))
        except ValueError:
            continue
    for index in range(expected):
        if index not in completed:
            return index
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("run_dir", type=Path)
    parser.add_argument("--chunk-lines", type=int, required=True)
    args = parser.parse_args()

    if args.chunk_lines < 1:
        raise SystemExit("chunk-lines must be greater than zero")

    run_dir = args.run_dir
    plan = read_plan(run_dir / "plan.txt")
    ports = tuple(int(value) for value in plan.get("ports", "3478,3479,5349").split(","))
    networks = read_networks(run_dir / "cidrs_input.txt")
    total = sum(network.num_addresses for network in networks) * len(ports)
    expected = (total + args.chunk_lines - 1) // args.chunk_lines
    index = first_pending_index(run_dir / "done", expected)
    if index is None:
        return

    offset = index * args.chunk_lines
    remaining = min(args.chunk_lines, total - offset)
    chunks_dir = run_dir / "chunks"
    chunks_dir.mkdir(parents=True, exist_ok=True)
    output = chunks_dir / f"targets_{index:04d}"
    temporary = output.with_suffix(".tmp")

    with temporary.open("w", encoding="ascii", buffering=1024 * 1024) as target:
        for network in networks:
            network_targets = network.num_addresses * len(ports)
            if offset >= network_targets:
                offset -= network_targets
                continue

            address_offset, port_offset = divmod(offset, len(ports))
            address = int(network.network_address) + address_offset
            network_end = int(network.broadcast_address)
            while address <= network_end and remaining > 0:
                while port_offset < len(ports) and remaining > 0:
                    target.write(f"{ipaddress.ip_address(address)}:{ports[port_offset]}\n")
                    port_offset += 1
                    remaining -= 1
                address += 1
                port_offset = 0
            offset = 0
            if remaining == 0:
                break

    if remaining != 0:
        temporary.unlink(missing_ok=True)
        raise SystemExit("failed to generate the complete chunk")
    os.replace(temporary, output)
    print(f"chunk_generated={output.name} lines={min(args.chunk_lines, total - index * args.chunk_lines)}")


if __name__ == "__main__":
    main()
