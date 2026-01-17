xorriso -as mkisofs \
  -o lfs-11.2-live.iso \
  -b boot/isolinux/isolinux.bin \
  -c boot/isolinux/boot.cat \
  -iso-level 3 \
  -no-emul-boot -boot-load-size 4 -boot-info-table \
  -V "LFS-LIVE" \
  -isohybrid-mbr /usr/share/syslinux/isohybrid_mbr.bin \
  iso/
