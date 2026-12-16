{
  lib,
  stdenv,
  runCommand,
  fetchurl,
  dpkg,
  kmod,
  sbsigntool,
  symlinkJoin,
  linuxPackages,
  gnupg,
  gawk,
  xz,
  pins ? ./sources.json,
  features ? { },
  ...
}:
let
  sources = builtins.fromJSON (builtins.readFile pins);
  inherit (sources) version;
  nvidiaVersion = sources.driver.version;
  inherit (linuxPackages) nvidiaPackages;
  driverPins = driver: {
    inherit (driver) version;
    sha256_64bit = driver.src.outputHash;
    openSha256 = driver.open.src.outputHash;
    settingsSha256 = driver.settings.src.outputHash;
    persistencedSha256 = driver.persistenced.src.outputHash;
  };
  drivers =
    with nvidiaPackages;
    map driverPins [
      production
      latest
    ];
  modDirVersion = "${version}-generic";
  debs = lib.mapAttrsToList (
    _: source:
    fetchurl {
      url = "https://archive.ubuntu.com/ubuntu/${source.path}";
      inherit (source) sha256;
    }
  ) sources.packages;

  keyring = fetchurl {
    url = "https://archive.ubuntu.com/ubuntu/pool/main/u/ubuntu-keyring/ubuntu-keyring_2023.11.28.1build1_all.deb";
    sha256 = "c377ccf26964f4c206c05c0bc7adb708e031beb919bb9a0ff63af983d064cd66";
  };

  updateTools = symlinkJoin {
    name = "ubuntu-boot-update-tools";
    paths = [
      gnupg
      gawk
      xz
    ];
    postBuild = ''
      ${dpkg}/bin/dpkg-deb -x ${keyring} .
      cp usr/share/keyrings/ubuntu-archive-keyring.gpg "$out/keyring.gpg"
      echo '${builtins.toJSON drivers}' > "$out/drivers.json"
    '';
  };
in
runCommand "linux-ubuntu-signed-${version}"
  {
    nativeBuildInputs = [
      dpkg
      kmod
      sbsigntool
    ];
    inherit debs;
    outputs = [
      "out"
      "modules"
      "configfile"
      "efi"
    ];
    passthru = {
      inherit
        version
        modDirVersion
        features
        stdenv
        pins
        updateTools
        ;
      driver = nvidiaPackages.mkDriver sources.driver;
      config = {
        isSet = option: option == "MODULES";
        isYes = option: option == "MODULES";
      };
      target = "bzImage";
      buildDTBs = false;
      isZen = false;
      kernelAtLeast = lib.versionAtLeast version;
      kernelOlder = lib.versionOlder version;
    };
    meta.platforms = [ "x86_64-linux" ];
  }
  ''
    for deb in $debs; do dpkg-deb -x "$deb" .; done
    mkdir -p "$efi" "$out" "$modules/lib"
    cp usr/lib/shim/shimx64.efi.signed.latest "$efi/shimx64.efi"
    cp usr/lib/shim/mmx64.efi "$efi/mmx64.efi"
    cp usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed "$efi/grubx64.efi"
    printf '%s\n' 'set prefix=($root)/grub' 'configfile $prefix/grub.cfg' > "$efi/grub.cfg"
    sbverify --list "$efi/shimx64.efi" | grep 'Microsoft Corporation'
    sbverify --list "$efi/grubx64.efi" | grep 'Canonical Ltd.'

    cp boot/vmlinuz-${modDirVersion} "$out/bzImage"
    cp boot/config-${modDirVersion} "$configfile"
    cp boot/System.map-${modDirVersion} "$out/System.map"
    mv usr/lib/modules "$modules/lib/"
    mv lib/modules/${modDirVersion}/kernel/nvidia-* "$modules/lib/modules/${modDirVersion}/kernel/"
    depmod -b "$modules" ${modDirVersion}
    for module in "$modules"/lib/modules/${modDirVersion}/kernel/nvidia-*/*.ko; do
      test "$(modinfo -F version "$module")" = '${nvidiaVersion}'
      test "$(modinfo -F sig_id "$module")" = 'PKCS#7'
    done
    sbverify --list "$out/bzImage" | grep 'Canonical Ltd.'
    grep -Fx 'CONFIG_MODULES=y' "$configfile"
    grep -Fx 'CONFIG_LOCK_DOWN_IN_SECURE_BOOT=y' "$configfile"
  ''
