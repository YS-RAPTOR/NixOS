{ den, ... }: {
  den.aspects.system.boot.secure-boot = {
    includes = [ den.aspects.system.boot.efi-grub ];

    nixos =
      {
        config,
        lib,
        pkgs,
        self',
        ...
      }:
      let
        kernel = self'.packages.ubuntu-secure-boot;
        esp = config.boot.loader.efi.efiSysMountPoint;
        efiFiles = [
          "grub.cfg"
          "grubx64.efi"
          "mmx64.efi"
          "shimx64.efi"
        ];
      in
      {
        assertions = [
          {
            assertion = config.boot.kernelPatches == [ ] && config.boot.kernel.randstructSeed == "";
            message = "The signed Ubuntu kernel cannot be patched locally.";
          }
        ];

        boot.kernelPackages = pkgs.linuxPackagesFor kernel;
        security.lsm = [ "lockdown" ];
        hardware.nvidia.package = lib.mkForce (kernel.driver // { open = kernel.modules; });

        system.systemBuilderCommands = ''
          ln -s ${kernel.efi} "$out/signed-efi"
          ln -s ${kernel.pins} "$out/secure-boot.json"
        '';

        systemd.services.nixos-update-install.preStart = ''
          test -f "$(< /var/lib/nixos-updater/result)/signed-efi/shimx64.efi" || {
            echo "Refusing to install an unsigned update." >&2
            exit 1
          }
        '';

        boot.loader.efi.canTouchEfiVariables = lib.mkForce false;
        boot.loader.grub = {
          extraFiles = lib.genAttrs' efiFiles (name: lib.nameValuePair "EFI/NixOS-Secure/${name}" "${kernel.efi}/${name}");
          extraInstallCommands = ''
            ${pkgs.diffutils}/bin/diff -qr "${kernel.efi}" "${esp}/EFI/NixOS-Secure"
            ${pkgs.gnused}/bin/sed -i '
              /^[[:space:]]*insmod efi_uga$/d
              /^[[:space:]]*loadfont /s/.*/if [ "$shim_lock" != y ]; then &; fi/
              s|if loadfont \(.*converted-font\.pf2\); then|if [ "$shim_lock" = y ]; then set menu_font=(memdisk)/fonts/unicode.pf2; else set menu_font=\1; fi\nif loadfont "$menu_font"; then|
            ' "${esp}/grub/grub.cfg"
          '';
        };
      };
  };
}
