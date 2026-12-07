"""R22v6 host slice: the verbatim body of CameraModel.a2OrdinaryBayerRAWFormat / a2FourCC with only the
inputs injected (lens, output formats, Bayer predicate). No AVFoundation session. usage: slice_v6_bayer.py CameraModel.swift OUT"""
import sys
s=open(sys.argv[1]).read()
a=s.index('    private func a2OrdinaryBayerRAWFormat(profile: A2ExposureProfile) -> OSType? {')
b=s.index('    private func a2WBFormatKey(_ device: AVCaptureDevice) -> String {',a)
body=s[a:b]
lines=body.split('\n')
assert lines[1].strip()=='let lens=profile.usability.map{CameraLens.a2Usability($0.lens)} ?? .main'
assert lines[2].strip()=='let formats=output.availableRawPhotoPixelFormatTypes'
body=body.replace('    private func a2OrdinaryBayerRAWFormat(profile: A2ExposureProfile) -> OSType? {',
 'func a2OrdinaryBayerRAWFormat(lens: CameraLens, available: [OSType]) -> OSType? {',1)
body=body.replace(lines[1]+'\n','',1).replace('let formats=output.availableRawPhotoPixelFormatTypes','let formats=available',1)
body=body.replace('AVCapturePhotoOutput.isBayerRAWPixelFormat','HostRAW.isBayer')
body=body.replace('    private static func a2FourCC','func a2FourCC')
out='import Foundation\nenum CameraLens { case ultraWide, main, telephoto }\n'+body
open(sys.argv[2],'x').write(out)
