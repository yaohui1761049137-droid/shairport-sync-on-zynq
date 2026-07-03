#!/bin/bash
SD_DEV=/dev/sdb
BOOT_MNT=/mnt/boot
ROOTFS_MNT=/mnt/rootfs
PRJ_NAME=prototype_test

echo "Unmounting partitions..."
sudo umount ${SD_DEV}1 ${SD_DEV}2 2>/dev/null

echo "Formatting ${SD_DEV}2 to ext4..."
sudo mkfs.ext4 -F ${SD_DEV}2

sudo mkdir -p $BOOT_MNT $ROOTFS_MNT
echo "Mounting partitions..."
sudo mount ${SD_DEV}1 $BOOT_MNT
sudo mount ${SD_DEV}2 $ROOTFS_MNT

echo "Flashing Boot partitions..."
sudo rm -rf $BOOT_MNT/*
sudo cp ~/peta_prj/$PRJ_NAME/images/linux/BOOT.BIN $BOOT_MNT/
sudo cp ~/peta_prj/$PRJ_NAME/images/linux/image.ub $BOOT_MNT/

echo "Extracting rootfs.tar.gz to ${SD_DEV}2..."
sudo rm -rf $ROOTFS_MNT/*
sudo tar -xzvf ~/peta_prj/$PRJ_NAME/images/linux/rootfs.tar.gz -C $ROOTFS_MNT/

sync
sudo umount $BOOT_MNT $ROOTFS_MNT
echo "SD card flashed successfully!"
