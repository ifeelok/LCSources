SDK := $(shell xcrun --sdk iphoneos --show-sdk-path)
TARGET := arm64-apple-ios16.0

all: LCSources.dylib

Bootstrap.o: Sources/Bootstrap.m
	xcrun clang -target $(TARGET) -isysroot $(SDK) -fobjc-arc -O2 -c $< -o $@

LCSources.dylib: Sources/LCSources.swift Bootstrap.o
	xcrun swiftc -emit-library -target $(TARGET) -sdk $(SDK) -O \
		-module-name LCSources \
		-Xlinker -install_name -Xlinker @rpath/LCSources.dylib \
		Sources/LCSources.swift Bootstrap.o \
		-framework Foundation -framework UIKit -framework SwiftUI -framework Combine \
		-o $@ || { echo "::error::build failed"; exit 1; }
	codesign --force --sign - $@
	ls -lh $@

clean:
	rm -f Bootstrap.o LCSources.dylib
