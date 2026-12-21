// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Windows.Media.Media3D;

namespace TimeCardControlCenter
{
    internal static class WiwiImuPose
    {
        // Mesh +X points away from the bracket and +Y away from the PCIe edge.
        // On WiWi with the BNO08x, these correspond to sensor +Y and -X.
        private static readonly Quaternion BoardToSensor =
            new Quaternion(new Vector3D(0, 0, 1), 90);
        private static readonly Quaternion ZUpToYUp =
            new Quaternion(new Vector3D(1, 0, 0), -90);

        internal static Quaternion BoardRotation(Quaternion sensor)
        {
            sensor.Normalize();
            return ZUpToYUp * sensor * BoardToSensor;
        }

        // Use only the horizontal direction of the board to aim the camera.
        // Pitch and roll stay relative to gravity, including on reset.
        internal static Quaternion CameraFor(Quaternion board)
        {
            Matrix3D basis = Matrix3D.Identity;
            basis.Rotate(board);
            double azimuth = basis.M11 * basis.M11 + basis.M13 * basis.M13 > 0.01
                ? Math.Atan2(basis.M13, basis.M11)
                // When the length is nearly vertical, use the face normal.
                : Math.Atan2(-basis.M31, basis.M33);
            return new Quaternion(new Vector3D(1, 0, 0), 21) *
                new Quaternion(new Vector3D(0, 1, 0), 72 + azimuth * 180 / Math.PI);
        }
    }
}
