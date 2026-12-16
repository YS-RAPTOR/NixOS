#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
current_system="$(nix eval --impure --raw --expr builtins.currentSystem)"
shopt -s nullglob

github_api() {
    local endpoint="$1"
    {
        if [[ -n ${GITHUB_TOKEN:-} ]]; then
            printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN"
        fi
    } | curl --config - -fsSL \
        -H "Accept: application/vnd.github+json" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        "https://api.github.com/$endpoint"
}

write_source() {
    local sources="$1" version="$2" url="$3" hash="$4" temporary
    temporary="$(mktemp "$sources.XXXXXX")"
    if ! jq --indent 4 \
        --arg system "$current_system" --arg version "$version" --arg url "$url" --arg hash "$hash" \
        '.platforms[$system] = { version: $version, url: $url, hash: $hash }' \
        "$sources" >"$temporary"; then
        rm -f "$temporary"
        return 1
    fi
    mv "$temporary" "$sources"
}

update_github_release() {
    local package="$1" config="$2" sources="$3"
    local repository asset_name asset_pattern release asset version url digest hash

    # Literal assets remain backward-compatible. Versioned filenames can use
    # assetPatterns instead; exactly one selector and one asset must match.
    jq --exit-status --arg system "$current_system" '
        .type == "github-release"
        and (.repository | type == "string" and test("^[^/]+/[^/]+$"))
        and (has("tagPattern") | not)
        and ((.tagPrefix // "v") | type == "string")
        and (
            [(.assets[$system] // null), (.assetPatterns[$system] // null)]
            | map(select(. != null))
            | length == 1 and all(.[]; type == "string" and length > 0)
        )
    ' "$config" >/dev/null || {
        echo "Invalid stable-release configuration for $package on $current_system" >&2
        return 1
    }

    repository="$(jq --raw-output .repository "$config")"
    asset_name="$(jq --raw-output --arg system "$current_system" '.assets[$system] // empty' "$config")"
    asset_pattern="$(jq --raw-output --arg system "$current_system" '.assetPatterns[$system] // empty' "$config")"
    release="$(github_api "repos/$repository/releases/latest")"

    jq --exit-status '.draft == false and .prerelease == false' <<<"$release" >/dev/null || {
        echo "Refusing a draft or prerelease for $package" >&2
        return 1
    }
    asset="$(
        jq --exit-status --compact-output --arg name "$asset_name" --arg pattern "$asset_pattern" '
            [.assets[] | select(
                if $pattern != "" then (.name | test($pattern)) else .name == $name end
            )]
            | if length == 1 then .[0] else error("Expected exactly one matching release asset") end
        ' <<<"$release"
    )"

    version="$(jq --raw-output --arg prefix "$(jq --raw-output '.tagPrefix // "v"' "$config")" '.tag_name | ltrimstr($prefix)' <<<"$release")"
    url="$(jq --raw-output .browser_download_url <<<"$asset")"
    digest="$(jq --raw-output '.digest // empty' <<<"$asset")"
    if [[ $digest == sha256:* ]]; then
        hash="$(nix hash convert --hash-algo sha256 --to sri "${digest#sha256:}")"
    else
        hash="$(nix store prefetch-file --json "$url" | jq --raw-output .hash)"
    fi

    write_source "$sources" "$version" "$url" "$hash"
}

# npm dist-tags select the version; optional URLs package a separately published runtime.
update_npm() {
    local package="$1" config="$2" sources="$3"
    local package_name tag encoded_name encoded_tag manifest version url hash

    package_name="$(jq --exit-status --raw-output '.package | select(type == "string" and length > 0)' "$config")"
    tag="$(jq --exit-status --raw-output '.tag // "latest" | select(type == "string" and length > 0)' "$config")"
    encoded_name="$(jq --null-input --raw-output --arg name "$package_name" '$name | @uri')"
    encoded_tag="$(jq --null-input --raw-output --arg tag "$tag" '$tag | @uri')"
    manifest="$(curl -fsSL "https://registry.npmjs.org/$encoded_name/$encoded_tag")"
    version="$(jq --exit-status --raw-output '.version | select(type == "string" and length > 0)' <<<"$manifest")"

    if jq --exit-status 'has("urls")' "$config" >/dev/null; then
        url="$(jq --exit-status --raw-output --arg system "$current_system" '.urls[$system] | select(type == "string" and startswith("https://"))' "$config")"
        url="${url//\{version\}/$version}"
        hash="$(nix store prefetch-file --json "$url" | jq --exit-status --raw-output .hash)"
    else
        url="$(jq --exit-status --raw-output '.dist.tarball | select(type == "string" and startswith("https://"))' <<<"$manifest")"
        hash="$(jq --exit-status --raw-output '.dist.integrity | select(type == "string" and length > 0)' <<<"$manifest")"
    fi

    write_source "$sources" "$version" "$url" "$hash"
    echo "Updated $package from $package_name@$tag ($version)"
}

update_manifest() {
    local package="$1" config="$2" sources="$3"
    local manifest_url manifest version url hash

    manifest_url="$(jq --exit-status --raw-output --arg system "$current_system" '.manifests[$system] | select(type == "string" and startswith("https://"))' "$config")"
    manifest="$(curl -fsSL "$manifest_url")"
    version="$(jq --exit-status --raw-output '.version | select(type == "string" and length > 0)' <<<"$manifest")"
    url="$(jq --exit-status --raw-output '.url | select(type == "string" and startswith("https://"))' <<<"$manifest")"
    hash="$(nix hash convert --hash-algo sha512 --to sri "$(jq --exit-status --raw-output '.sha512 | select(test("^[0-9a-f]{128}$"))' <<<"$manifest")")"

    write_source "$sources" "$version" "$url" "$hash"
    echo "Updated $package from $manifest_url ($version)"
}

update_ubuntu_secure_boot() (
    local package=$1 config=$2 sources=$3 booted=/run/booted-system/secure-boot.json
    local tmp tools suite release section url digest
    [[ $(</proc/sys/kernel/hostname) == "$(jq -r .host "$config")" ]] || return 0
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    if [[ -f $booted ]] && jq -se '
        def versions: [.version, .driver.version] | map([splits("[.-]") | tonumber]);
        (.[0] | versions) as $old | (.[1] | versions) as $new | $new[0] > $old[0] or $new[1] > $old[1]
    ' "$sources" "$booted" >/dev/null; then
        cp "$booted" "$sources"
    fi

    trap 'echo "Secure Boot update failed. Keeping the previous kernel and NVIDIA driver." >&2; exit 0' ERR
    tools=$(nix build --no-link --print-out-paths "path:$root#$package.updateTools")
    PATH="$tools/bin:$PATH"
    suite=$(jq -er .suite "$config")
    for release in "$suite" "$suite-updates"; do
        url="https://archive.ubuntu.com/ubuntu/dists/$release"
        curl -fsSL --max-time 45 "$url/InRelease" | gpgv --keyring "$tools/keyring.gpg" --output - - >"$tmp/release"
        [[ $(awk '$1 == "Suite:" {print $2}' "$tmp/release") == "$release" ]]
        for section in main restricted; do
            digest=$(awk -v path="$section/binary-amd64/Packages.xz" 'length($1) == 64 && $3 == path {print $1}' "$tmp/release")
            [[ $digest =~ ^[a-f0-9]{64}$ ]]
            curl -fsSL --max-time 45 "$url/$section/binary-amd64/by-hash/SHA256/$digest" -o "$tmp/index.xz"
            echo "$digest  $tmp/index.xz" | sha256sum -c --status
            xzcat "$tmp/index.xz" >>"$tmp/packages"
        done
    done

    awk -v RS='' '/^Package: (shim-signed|grub-efi-amd64-signed|linux-(image|modules)-([0-9]|nvidia-[0-9]+-open-))/ {print $0 "\n"}' "$tmp/packages" |
        jq -Rs --indent 4 --slurpfile drivers "$tools/drivers.json" --slurpfile pins "$sources" '
            def ver: [splits("[.-]") | tonumber];
            def record: [splits("\n") | capture("^(?<key>Package|Filename|SHA256|Depends): (?<value>.+)$")] | from_entries;
            INDEX(splits("\n\n") | record | select(.Package); .Package) as $packages |
            def pin($name): $packages[$name] | select(.) | {path: .Filename, sha256: .SHA256};
            $pins[0] as $old |
            INDEX(($drivers[0] + [$old.driver])[]; .version) as $known |
            [$packages[] | select(.Package | startswith("linux-modules-nvidia-")) |
                (.Package | capture("-open-(?<v>[0-9.]+-[0-9]+)-generic$").v) as $kernel |
                (.Depends | capture("nvidia-kernel-common-[0-9]+ \\(>= (?<v>[0-9.]+)\\)").v) as $version |
                select($known[$version] and ($kernel | ver) >= ($old.version | ver) and ($version | ver) >= ($old.driver.version | ver)) |
                {version: $kernel, driver: $known[$version], packages: {
                    grub: pin("grub-efi-amd64-signed"), shim: pin("shim-signed"),
                    image: pin("linux-image-\($kernel)-generic"), modules: pin("linux-modules-\($kernel)-generic"), nvidia: pin(.Package)
                }}
            ] | max_by([.version, .driver.version] | map(ver)) // $old
        ' >"$tmp/candidate"
    jq -se '.[0] == .[1]' "$sources" "$tmp/candidate" >/dev/null && return 0
    flake="path:$root" candidate="$tmp/candidate" nix build --no-link --impure --expr '
        let
            packages = (builtins.getFlake (builtins.getEnv "flake")).packages.x86_64-linux;
            kernel = packages.ubuntu-secure-boot.override { pins = builtins.getEnv "candidate"; };
        in [ kernel kernel.driver kernel.driver.settings ]
    '
    mv "$tmp/candidate" "$sources"
)

update_package() {
    local package="$1" config="$root/packages/$1/update.json" sources="$root/packages/$1/sources.json"
    if [[ ! -f $config || ! -f $sources ]]; then
        echo "Missing update configuration or sources for: $package" >&2
        return 1
    fi
    case "$(jq --raw-output '.type // empty' "$config")" in
    ubuntu-secure-boot)
        update_ubuntu_secure_boot "$package" "$config" "$sources"
        return 0
        ;;
    github-release) update_github_release "$package" "$config" "$sources" ;;
    npm) update_npm "$package" "$config" "$sources" ;;
    manifest) update_manifest "$package" "$config" "$sources" ;;
    *)
        echo "Unsupported update type for: $package" >&2
        return 1
        ;;
    esac
    echo "Building $package..."
    nix build "path:$root#$package" --no-link
}

if (($# > 0)); then
    for package in "$@"; do update_package "$package"; done
else
    for config in "$root"/packages/*/update.json; do
        update_package "$(basename "$(dirname "$config")")"
    done
fi
