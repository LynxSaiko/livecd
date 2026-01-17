#!/bin/bash
# Script to make the Linux From Scratch Live ISO

# Check for required tools
if [[ ! -f /usr/bin/mksquashfs ]]; then
  echo "ERROR: mksquashfs not found in /usr/bin"
  echo "Please install squashfs-tools package first"
  exit 1
fi

if [[ ! -f /usr/bin/mmd ]]; then
  echo "ERROR: mmd not found in /usr/bin"
  echo "Please install mtools package first"
  exit 1
fi

# Check for zstd
if ! command -v zstd &> /dev/null; then
  echo "ERROR: zstd not found"
  echo "Please install zstd package:"
  echo "  sudo apt-get install zstd  # Debian/Ubuntu"
  echo "  sudo yum install zstd      # RHEL/CentOS"
  exit 1
fi

# Check for other required tools
for tool in xorriso grub-mkstandalone mkfs.msdos; do
  if ! command -v $tool &> /dev/null; then
    echo "ERROR: $tool not found"
    echo "Please install required packages:"
    echo "  xorriso, grub-efi, dosfstools"
    exit 1
  fi
done

# Change these as needed
ROOT="/media/EXSTOR/lfs-iso/chroot"        # LFS Chroot
TEMP_DIR="/media/EXSTOR/lfs-iso"           # Working directory
FIRMWARE_VERSION="20230625"                # Firmware version
KERNEL_VER="5.10.195"                      # Kernel version

echo "================================================"
echo "Linux From Scratch Live ISO Builder"
echo "Kernel Version: $KERNEL_VER"
echo "Compression: ZSTD"
echo "================================================"

# Check if chroot exists
if [[ ! -d "$ROOT" ]]; then
  echo "ERROR: Chroot directory not found: $ROOT"
  echo "Please create/build your LFS system first"
  exit 1
fi

cd $TEMP_DIR

# Install Linux Firmware
echo "Installing Linux Firmware..."
if [[ ! -f "linux-firmware-$FIRMWARE_VERSION.tar.xz" ]]; then
  wget -q --show-progress \
    https://cdn.kernel.org/pub/linux/kernel/firmware/linux-firmware-$FIRMWARE_VERSION.tar.xz
fi

tar -xf linux-firmware-$FIRMWARE_VERSION.tar.xz
cd linux-firmware-$FIRMWARE_VERSION

# Install the compressed firmware files
echo "Installing firmware to chroot..."
make DESTDIR=$ROOT FIRMWAREDIR=/usr/lib/firmware install-xz
cd ..

# Install mkinitramfs and make the initrd with ZSTD compression
echo "Setting up mkinitramfs with ZSTD compression..."
mkdir -p $ROOT/usr/sbin $ROOT/usr/share/mkinitramfs

cat > $ROOT/usr/sbin/mkinitramfs << "EOF"
#!/bin/bash
# This file based in part on the mkinitramfs script for the LFS LiveCD
# written by Alexander E. Patrakov and Jeremy Huntwork.
# Modified to use ZSTD compression

copy()
{
  local file

  if [ "$2" = "lib" ]; then
    file=$(PATH=/usr/lib type -p $1)
  else
    file=$(type -p $1)
  fi

  if [ -n "$file" ] ; then
    cp $file $WDIR/usr/$2
  else
    echo "Missing required file: $1 for directory $2"
    rm -rf $WDIR
    exit 1
  fi
}

if [ -z $1 ] ; then
  INITRAMFS_FILE=initrd.img-no-kmods
else
  KERNEL_VERSION=$1
  INITRAMFS_FILE=initrd.img-$KERNEL_VERSION
fi

if [ -n "$KERNEL_VERSION" ] && [ ! -d "/usr/lib/modules/$1" ] ; then
  echo "No modules directory named $1"
  exit 1
fi

printf "Creating $INITRAMFS_FILE with ZSTD compression... "

binfiles="sh cat cp dd killall ls mkdir mknod mount "
binfiles="$binfiles umount sed sleep ln rm uname"
binfiles="$binfiles readlink basename"

# Systemd installs udevadm in /bin. Other udev implementations have it in /sbin
if [ -x /usr/bin/udevadm ] ; then binfiles="$binfiles udevadm"; fi

sbinfiles="modprobe blkid switch_root"

# Optional files and locations
for f in mdadm mdmon udevd udevadm; do
  if [ -x /usr/sbin/$f ] ; then sbinfiles="$sbinfiles $f"; fi
done

# Add lvm if present (cannot be done with the others because it
# also needs dmsetup
if [ -x /usr/sbin/lvm ] ; then sbinfiles="$sbinfiles lvm dmsetup"; fi

unsorted=$(mktemp /tmp/unsorted.XXXXXXXXXX)

DATADIR=/usr/share/mkinitramfs
INITIN=init.in

# Create a temporary working directory
WDIR=$(mktemp -d /tmp/initrd-work.XXXXXXXXXX)

# Create base directory structure
mkdir -p $WDIR/{dev,run,sys,proc,usr/{bin,lib/{firmware,modules},sbin}}
mkdir -p $WDIR/etc/{modprobe.d,udev/rules.d}
touch $WDIR/etc/modprobe.d/modprobe.conf
ln -s usr/bin  $WDIR/bin
ln -s usr/lib  $WDIR/lib
ln -s usr/sbin $WDIR/sbin
ln -s lib      $WDIR/lib64

# Create necessary device nodes
mknod -m 640 $WDIR/dev/console c 5 1
mknod -m 664 $WDIR/dev/null    c 1 3

# Install the udev configuration files
if [ -f /etc/udev/udev.conf ]; then
  cp /etc/udev/udev.conf $WDIR/etc/udev/udev.conf
fi

for file in $(find /etc/udev/rules.d/ -type f) ; do
  cp $file $WDIR/etc/udev/rules.d
done

# Install any firmware present
cp -a /usr/lib/firmware $WDIR/usr/lib

# Copy the RAID configuration file if present
if [ -f /etc/mdadm.conf ] ; then
  cp /etc/mdadm.conf $WDIR/etc
fi

# Install the init file
install -m0755 $DATADIR/$INITIN $WDIR/init

if [  -n "$KERNEL_VERSION" ] ; then
  if [ -x /usr/bin/kmod ] ; then
    binfiles="$binfiles kmod"
  else
    binfiles="$binfiles lsmod"
    sbinfiles="$sbinfiles insmod"
  fi
fi

# Install basic binaries
for f in $binfiles ; do
  ldd /usr/bin/$f | sed "s/\t//" | cut -d " " -f1 >> $unsorted
  copy /usr/bin/$f bin
done

for f in $sbinfiles ; do
  ldd /usr/sbin/$f | sed "s/\t//" | cut -d " " -f1 >> $unsorted
  copy $f sbin
done

# Add udevd libraries if not in /usr/sbin
if [ -x /usr/lib/udev/udevd ] ; then
  ldd /usr/lib/udev/udevd | sed "s/\t//" | cut -d " " -f1 >> $unsorted
elif [ -x /usr/lib/systemd/systemd-udevd ] ; then
  ldd /usr/lib/systemd/systemd-udevd | sed "s/\t//" | cut -d " " -f1 >> $unsorted
fi

# Add module symlinks if appropriate
if [ -n "$KERNEL_VERSION" ] && [ -x /usr/bin/kmod ] ; then
  ln -s kmod $WDIR/usr/bin/lsmod
  ln -s kmod $WDIR/usr/bin/insmod
fi

# Add lvm symlinks if appropriate
# Also copy the lvm.conf file
if  [ -x /usr/sbin/lvm ] ; then
  ln -s lvm $WDIR/usr/sbin/lvchange
  ln -s lvm $WDIR/usr/sbin/lvrename
  ln -s lvm $WDIR/usr/sbin/lvextend
  ln -s lvm $WDIR/usr/sbin/lvcreate
  ln -s lvm $WDIR/usr/sbin/lvdisplay
  ln -s lvm $WDIR/usr/sbin/lvscan

  ln -s lvm $WDIR/usr/sbin/pvchange
  ln -s lvm $WDIR/usr/sbin/pvck
  ln -s lvm $WDIR/usr/sbin/pvcreate
  ln -s lvm $WDIR/usr/sbin/pvdisplay
  ln -s lvm $WDIR/usr/sbin/pvscan

  ln -s lvm $WDIR/usr/sbin/vgchange
  ln -s lvm $WDIR/usr/sbin/vgcreate
  ln -s lvm $WDIR/usr/sbin/vgscan
  ln -s lvm $WDIR/usr/sbin/vgrename
  ln -s lvm $WDIR/usr/sbin/vgck
  # Conf file(s)
  cp -a /etc/lvm $WDIR/etc
fi

# Install libraries
sort $unsorted | uniq | while read library ; do
# linux-vdso and linux-gate are pseudo libraries and do not correspond to a file
# libsystemd-shared is in /lib/systemd, so it is not found by copy, and
# it is copied below anyway
  if [[ "$library" == linux-vdso.so.1 ]] ||
     [[ "$library" == linux-gate.so.1 ]] ||
     [[ "$library" == libsystemd-shared* ]]; then
    continue
  fi

  copy $library lib
done

if [ -d /usr/lib/udev ]; then
  cp -a /usr/lib/udev $WDIR/usr/lib
fi
if [ -d /usr/lib/systemd ]; then
  cp -a /usr/lib/systemd $WDIR/usr/lib
fi
if [ -d /usr/lib/elogind ]; then
  cp -a /usr/lib/elogind $WDIR/usr/lib
fi

# Install the kernel modules if requested
if [ -n "$KERNEL_VERSION" ]; then
  find \
     /usr/lib/modules/$KERNEL_VERSION/kernel/{crypto,fs,lib}                      \
     /usr/lib/modules/$KERNEL_VERSION/kernel/drivers/{block,ata,nvme,md,firewire} \
     /usr/lib/modules/$KERNEL_VERSION/kernel/drivers/{scsi,message,pcmcia,virtio} \
     /usr/lib/modules/$KERNEL_VERSION/kernel/drivers/usb/{host,storage}           \
     -type f 2> /dev/null | cpio --make-directories -p --quiet $WDIR

  cp /usr/lib/modules/$KERNEL_VERSION/modules.{builtin,order} \
            $WDIR/usr/lib/modules/$KERNEL_VERSION
  if [ -f /usr/lib/modules/$KERNEL_VERSION/modules.builtin.modinfo ]; then
    cp /usr/lib/modules/$KERNEL_VERSION/modules.builtin.modinfo \
            $WDIR/usr/lib/modules/$KERNEL_VERSION
  fi

  depmod -b $WDIR $KERNEL_VERSION
fi

# Use ZSTD compression instead of gzip
( cd $WDIR ; find . | cpio -o -H newc --quiet | zstd -19 --ultra ) > $INITRAMFS_FILE

# Prepare early loading of microcode if available
if ls /usr/lib/firmware/intel-ucode/* >/dev/null 2>&1 ||
   ls /usr/lib/firmware/amd-ucode/*   >/dev/null 2>&1; then

# first empty WDIR to reuse it
  rm -r $WDIR/*

  DSTDIR=$WDIR/kernel/x86/microcode
  mkdir -p $DSTDIR

  if [ -d /usr/lib/firmware/amd-ucode ]; then
    cat /usr/lib/firmware/amd-ucode/microcode_amd*.bin > $DSTDIR/AuthenticAMD.bin
  fi

  if [ -d /usr/lib/firmware/intel-ucode ]; then
    cat /usr/lib/firmware/intel-ucode/* > $DSTDIR/GenuineIntel.bin
  fi

  ( cd $WDIR; find . | cpio -o -H newc --quiet ) > microcode.img
  cat microcode.img $INITRAMFS_FILE > tmpfile
  mv tmpfile $INITRAMFS_FILE
  rm microcode.img
fi

# Remove the temporary directories and files
rm -rf $WDIR $unsorted
printf "done.\n"
EOF

cat > $ROOT/usr/share/mkinitramfs/init.in<< "EOF" 
#!/bin/sh

PATH=/usr/bin:/usr/sbin
export PATH

problem()
{
   printf "Encountered a problem!\n\nDropping you to a shell.\n\n"
   sh
}

no_device()
{
   printf "The device %s, which is supposed to contain the\n" $1
   printf "root file system, does not exist.\n"
   printf "Please fix this problem and exit this shell.\n\n"
}

no_mount()
{
   printf "Could not mount device %s\n" $1
   printf "Sleeping forever. Please reboot and fix the kernel command line.\n\n"
   printf "Maybe the device is formatted with an unsupported file system?\n\n"
   printf "Or maybe filesystem type autodetection went wrong, in which case\n"
   printf "you should add the rootfstype=... parameter to the kernel command line.\n\n"
   printf "Available partitions:\n"
}

do_mount_root()
{
   # Make Temporary Directories
   mkdir /.root
   mkdir -p /mnt
   mkdir -p /squash
   # Make the loopback interface for the squashfs mount
   mknod /dev/loop0 b 7 0
   device="/dev/disk/by-label/lfs"
   # Mount Rootfs
   echo "Mounting USB Container Drive"
   # Mount the actual drive to mount the squashfs
   mount $device /mnt
   echo "Mounting squashfs as overlay"
   # Cow = Copy on Write, really just a name
   mkdir -p /cow
   # Create a ram tmpfs on the entire folder
   mount -t tmpfs tmpfs /cow
   # This is where the changes are stored
   mkdir -p /cow/mod
   # Overlayfs needs a buffer directory
   mkdir -p /cow/buffer

   mount /mnt/boot/lfs.squashfs /squash -t squashfs -o loop
   mount -t overlay -o lowerdir=/squash,upperdir=/cow/mod,workdir=/cow/buffer overlay /.root
   # Expose the changes directory and the carrier drive to the user
   mkdir -p /.root/mnt/changes
   mkdir -p /.root/mnt/container
   mount --bind /cow/mod /.root/mnt/changes
   mount --bind /mnt /.root/mnt/container
}

do_try_resume()
{
   case "$resume" in
      UUID=* ) eval $resume; resume="/dev/disk/by-uuid/$UUID"  ;;
      LABEL=*) eval $resume; resume="/dev/disk/by-label/$LABEL" ;;
   esac

   if $noresume || ! [ -b "$resume" ]; then return; fi

   ls -lH "$resume" | ( read x x x x maj min x
       echo -n ${maj%,}:$min > /sys/power/resume )
}

init=/sbin/init
root=
rootdelay=
rootfstype=auto
ro="ro"
rootflags=
device=
resume=
noresume=false

mount -n -t devtmpfs devtmpfs /dev
mount -n -t proc     proc     /proc
mount -n -t sysfs    sysfs    /sys
mount -n -t tmpfs    tmpfs    /run

read -r cmdline < /proc/cmdline

for param in $cmdline ; do
  case $param in
    init=*      ) init=${param#init=}             ;;
    root=*      ) root=${param#root=}             ;;
    rootdelay=* ) rootdelay=${param#rootdelay=}   ;;
    rootfstype=*) rootfstype=${param#rootfstype=} ;;
    rootflags=* ) rootflags=${param#rootflags=}   ;;
    resume=*    ) resume=${param#resume=}         ;;
    noresume    ) noresume=true                   ;;
    ro          ) ro="ro"                         ;;
    rw          ) ro="rw"                         ;;
  esac
done

# udevd location depends on version
if [ -x /sbin/udevd ]; then
  UDEVD=/sbin/udevd
elif [ -x /lib/udev/udevd ]; then
  UDEVD=/lib/udev/udevd
elif [ -x /lib/systemd/systemd-udevd ]; then
  UDEVD=/lib/systemd/systemd-udevd
else
  echo "Cannot find udevd nor systemd-udevd"
  problem
fi

${UDEVD} --daemon --resolve-names=never
udevadm trigger
udevadm settle

if [ -f /etc/mdadm.conf ] ; then mdadm -As                       ; fi
if [ -x /sbin/vgchange  ] ; then /sbin/vgchange -a y > /dev/null ; fi
if [ -n "$rootdelay"    ] ; then sleep "$rootdelay"              ; fi

do_try_resume # This function will not return if resuming from disk
do_mount_root

killall -w ${UDEVD##*/}

exec switch_root /.root "$init" "$@"
EOF

chmod 0755 $ROOT/usr/sbin/mkinitramfs

# =============== BAGIAN SELANJUTNYA SAMA TAPI DENGAN ZSTD ===============

# Make the ISO directory structure
echo "Creating ISO directory structure..."
cd $TEMP_DIR
rm -rf ISO
mkdir -p ISO
cd ISO
mkdir -p boot/grub buffer mod isolinux unmod

# Setup ISOLinux for Legacy BIOS booting
echo "Setting up ISOLinux for BIOS boot..."
cd $TEMP_DIR

if [[ ! -f "syslinux-6.04-pre1.tar.xz" ]]; then
  wget -q --show-progress \
    https://mirrors.edge.kernel.org/pub/linux/utils/boot/syslinux/Testing/6.04/syslinux-6.04-pre1.tar.xz
fi

tar -xf syslinux-6.04-pre1.tar.xz
cd syslinux-6.04-pre1

# Copy files from syslinux archive to the ISOLinux directory
cp bios/com32/elflink/ldlinux/ldlinux.c32 $TEMP_DIR/ISO/isolinux/
cp bios/core/isolinux.bin $TEMP_DIR/ISO/isolinux/
cp bios/com32/elflink/ldlinux/ldlinux.elf $TEMP_DIR/ISO/isolinux/
cp bios/mbr/isohdpfx.bin $TEMP_DIR/ISO/isolinux/

# Make a ISOLinux configuration file
cat > $TEMP_DIR/ISO/isolinux/isolinux.cfg << "EOF"
menu hshift 4
menu width 70
menu title Linux From Scratch GNU/Linux Live Boot (Legacy Boot)
DEFAULT Linux From Scratch GNU/Linux
LABEL Linux From Scratch GNU/Linux
  SAY "Linux From Scratch"
  linux /boot/vmlinuz-5.10.195
  APPEND initrd=/boot/initrd.img-5.10.195
EOF

# EFI Boot Setup
echo "Setting up EFI boot..."
cd $TEMP_DIR/ISO/boot/grub

# Copy the EFI modules
mkdir -p x86_64-efi
if [[ -d "$ROOT/usr/lib/grub/x86_64-efi" ]]; then
  cp -rp $ROOT/usr/lib/grub/x86_64-efi/*.mod x86_64-efi/ 2>/dev/null || true
fi

# Copy the EFI Font
mkdir -p fonts
if [[ -f "$ROOT/usr/share/grub/unicode.pf2" ]]; then
  cp -p $ROOT/usr/share/grub/unicode.pf2 fonts/
fi

# Make a configuration file
cat > $TEMP_DIR/ISO/boot/grub/grub.cfg << "EOF"
set default=0
set timeout=5
insmod ext2
insmod iso9660
set loop=(cd0)

insmod efi_gop
insmod efi_uga
insmod font

search --no-floppy --label lfs --set root
set prefix=($root)/boot/grub

if loadfont ${prefix}/unicode.pf2
then
insmod gfxterm
set gfxmode=auto
set gfxpayload=keep
terminal_output gfxterm
fi

menuentry --hotkey=l 'Linux From Scratch' {
   echo   'Loading /boot/vmlinuz-5.10.195 ...'
   linux  /boot/vmlinuz-5.10.195 console=tty0 rw rootdelay=5
   echo   'Loading /boot/initrd.img-5.10.195 ...'
   initrd /boot/initrd.img-5.10.195
}
menuentry --hotkey=r 'Reboot' {
   reboot
}
EOF

# Setup the efi.img file
echo "Creating EFI boot image..."
cd $TEMP_DIR/ISO

# Generate a .efi file
grub-mkstandalone \
    --format=x86_64-efi \
    --output=$TEMP_DIR/bootx64.efi \
    --locales="" \
    --fonts="" \
    --compress xz \
    boot/grub/grub.cfg

# Create and populate efi.img
cd $TEMP_DIR
dd if=/dev/zero of=efi.img bs=512 count=2880 2>/dev/null
mkfs.msdos -F 12 -n 'LFS' efi.img 2>/dev/null

# Use mtools to inject the bootx64.efi
mmd -i efi.img ::EFI 2>/dev/null
mmd -i efi.img ::EFI/BOOT 2>/dev/null
mcopy -i efi.img $TEMP_DIR/bootx64.efi ::EFI/BOOT/bootx64.efi 2>/dev/null

# Copy the efi.img into the boot/grub directory
cp efi.img $TEMP_DIR/ISO/boot/grub/

# Generate the initramfs
echo "Generating initramfs with ZSTD..."
# Mount Temporary File Systems
if [[ ! $(mount | grep "$ROOT/proc") ]]; then
  mount --bind /dev $ROOT/dev
  mount --bind /dev/pts $ROOT/dev/pts
  mount --bind /proc $ROOT/proc
  mount --bind /sys $ROOT/sys
fi

# Check if zstd exists in chroot
if ! chroot "$ROOT" /bin/bash -c "command -v zstd" &> /dev/null; then
  echo "Installing zstd in chroot..."
  # Copy zstd binary from host to chroot
  ZSTD_BIN=$(command -v zstd)
  if [[ -f "$ZSTD_BIN" ]]; then
    cp "$ZSTD_BIN" "$ROOT/usr/bin/"
    # Copy libraries if needed
    ldd "$ZSTD_BIN" | grep -o '/lib.*\.so[^ ]*' | while read lib; do
      if [[ -f "$lib" ]]; then
        cp "$lib" "$ROOT$(dirname "$lib")/" 2>/dev/null || true
      fi
    done
  fi
fi

# Run mkinitramfs in chroot
chroot "$ROOT" /usr/bin/env -i \
    HOME=/root \
    PATH=/usr/bin:/usr/sbin \
    /bin/bash -c "cd / && mkinitramfs $KERNEL_VER"

# Copy the kernel and initrd from the chroot to the ISO
cp $ROOT/boot/vmlinuz-* $TEMP_DIR/ISO/boot/ 2>/dev/null || true
cp $ROOT/initrd* $TEMP_DIR/ISO/boot/ 2>/dev/null || true

# Check if kernel files exist
if [[ ! -f $TEMP_DIR/ISO/boot/vmlinuz-$KERNEL_VER ]]; then
  echo "WARNING: Kernel vmlinuz-$KERNEL_VER not found in chroot"
  echo "Looking for kernel files..."
  find $ROOT/boot -name "vmlinuz*" -exec cp {} $TEMP_DIR/ISO/boot/ \;
fi

# Unmount temporary file systems
echo "Unmounting chroot filesystems..."
umount $ROOT/dev/pts 2>/dev/null || true
umount $ROOT/dev 2>/dev/null || true
umount $ROOT/proc 2>/dev/null || true
umount $ROOT/sys 2>/dev/null || true

# Create squashfs filesystem with ZSTD
echo "Creating squashfs filesystem with ZSTD compression..."
cd $TEMP_DIR

# Check if root directory exists and has content
if [[ -d "$ROOT" && "$(ls -A $ROOT)" ]]; then
  # Use ZSTD compression with maximum compression level
  mksquashfs $ROOT lfs.squashfs \
    -comp zstd \
    -Xcompression-level 19 \
    -b 256K \
    -no-exports \
    -all-root \
    -progress
  
  echo "Squashfs created. Size: $(du -h lfs.squashfs | cut -f1)"
  
  # Copy the squashfs file to the boot directory
  cp lfs.squashfs $TEMP_DIR/ISO/boot/
else
  echo "ERROR: Chroot directory is empty or doesn't exist"
  exit 1
fi

# Create ISO
echo "Creating final ISO..."
cd $TEMP_DIR/ISO

xorriso -as mkisofs \
  -isohybrid-mbr $TEMP_DIR/ISO/isolinux/isohdpfx.bin \
  -c isolinux/boot.cat \
  -b isolinux/isolinux.bin \
  -no-emul-boot \
  -boot-load-size 4 \
  -boot-info-table \
  -eltorito-alt-boot \
  -e boot/grub/efi.img \
  -no-emul-boot \
  -isohybrid-gpt-basdat \
  -o $TEMP_DIR/lfs-live-5.10.195-zstd.iso \
  -V "LFS_LIVE_ZSTD" \
  .

# Copy ISO to temp dir and show path
cp $TEMP_DIR/lfs-live-5.10.195-zstd.iso $TEMP_DIR/
echo "================================================"
echo "ISO created successfully with ZSTD compression!"
echo "Location: $(readlink -f $TEMP_DIR/lfs-live-5.10.195-zstd.iso)"
echo "Size: $(du -h $TEMP_DIR/lfs-live-5.10.195-zstd.iso | cut -f1)"
echo "================================================"

# Cleanup temporary files
rm -f $TEMP_DIR/bootx64.efi $TEMP_DIR/efi.img
