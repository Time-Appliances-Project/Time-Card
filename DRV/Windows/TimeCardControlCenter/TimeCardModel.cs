// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Media.Media3D;

namespace TimeCardControlCenter
{
    // Shared TCM1 geometry. Every triangle has positions, normals and UVs.
    internal static class TimeCardModel
    {
        private static Stream Open(string name)
        {
            return typeof(TimeCardModel).Assembly.GetManifestResourceStream("TimeCard.Model." + name)
                ?? throw new InvalidDataException("Missing Time Card model resource " + name);
        }

        private static Material Surface(uint id)
        {
            if (id < 2)
            {
                using (Stream source = Open(id == 0 ? "TimeCardFront.jpg" : "TimeCardBack.jpg"))
                {
                    BitmapImage image = new BitmapImage();
                    image.BeginInit();
                    image.CacheOption = BitmapCacheOption.OnLoad;
                    image.StreamSource = source;
                    image.EndInit();
                    image.Freeze();
                    var brush = new ImageBrush(image) { Stretch = Stretch.Fill };
                    // WPF normalizes brush space to each mesh's texture bounds.
                    // Map the full photo so raised parts retain their original UVs.
                    brush.ViewportUnits = BrushMappingMode.Absolute;
                    brush.Viewport = new Rect(0, 0, 1, 1);
                    return new EmissiveMaterial(brush);
                }
            }
            var paint = Color.FromRgb((byte)(id >> 16), (byte)(id >> 8), (byte)id);
            var result = new MaterialGroup();
            result.Children.Add(new DiffuseMaterial(new SolidColorBrush(paint)));
            result.Children.Add(new SpecularMaterial(new SolidColorBrush(Color.FromRgb(65, 65, 65)), 24));
            return result;
        }

        internal static Model3DGroup Load()
        {
            var model = new Model3DGroup();
            using (var r = new BinaryReader(Open("TimeCard.mesh")))
            {
                if (r.ReadUInt32() != 0x314D4354) throw new InvalidDataException();
                int groups = r.ReadInt32();
                if (groups < 2 || groups > 64) throw new InvalidDataException();
                for (int k = 0; k < groups; k++)
                {
                    uint material = r.ReadUInt32();
                    int count = r.ReadInt32();
                    if (count < 3 || count % 3 != 0 || count > (r.BaseStream.Length - r.BaseStream.Position) / 32)
                        throw new InvalidDataException();
                    var positions = new Point3DCollection(count);
                    var normals = new Vector3DCollection(count);
                    var uv = new PointCollection(count);
                    for (int i = 0; i < count; i++)
                    {
                        positions.Add(new Point3D(r.ReadSingle(), r.ReadSingle(), r.ReadSingle()));
                        normals.Add(new Vector3D(r.ReadSingle(), r.ReadSingle(), r.ReadSingle()));
                        uv.Add(new Point(r.ReadSingle(), r.ReadSingle()));
                    }
                    var mesh = new MeshGeometry3D { Positions = positions, Normals = normals, TextureCoordinates = uv };
                    var part = new GeometryModel3D(mesh, Surface(material));
                    part.Freeze();
                    model.Children.Add(part);
                }
                if (r.BaseStream.Position != r.BaseStream.Length) throw new InvalidDataException();
            }
            return model;
        }
    }
    // Remote Desktop and machines without a usable WPF 3D device update only
    // on sensor, orbit or layout changes. Reuse a bounded color and depth buffer.
    internal sealed class SoftwareCard
    {
        private sealed class Part
        {
            internal Point3D[] Points;
            internal Point[] UV;
            internal int[] Texture;
            internal int Width, Height, Color;

            private static int Blend(int a, int b, int weight)
            {
                unchecked
                {
                    int rb = ((a & 0xff00ff)*(256-weight) + (b & 0xff00ff)*weight) >> 8;
                    int g = ((a & 0xff00)*(256-weight) + (b & 0xff00)*weight) >> 8;
                    return (rb & 0xff00ff) | (g & 0xff00);
                }
            }

            internal int Sample(double u, double v)
            {
                double x = Math.Max(0, Math.Min(Width - 1, u*Width - 0.5));
                double y = Math.Max(0, Math.Min(Height - 1, v*Height - 0.5));
                int left = (int)x, top = (int)y, right = Math.Min(left+1, Width-1);
                int row = top*Width, next = Math.Min(top+1, Height-1)*Width;
                int wx = (int)((x-left)*256), wy = (int)((y-top)*256);
                return Blend(Blend(Texture[row+left], Texture[row+right], wx),
                    Blend(Texture[next+left], Texture[next+right], wx), wy);
            }
        }

        private readonly System.Collections.Generic.List<Part> parts =
            new System.Collections.Generic.List<Part>();
        private WriteableBitmap frame;
        private int[] colors;
        private double[] depth;

        internal SoftwareCard(Model3DGroup card)
        {
            foreach (GeometryModel3D item in card.Children)
            {
                var mesh = (MeshGeometry3D)item.Geometry;
                var part = new Part { Points = new Point3D[mesh.Positions.Count], UV = new Point[mesh.Positions.Count] };
                mesh.Positions.CopyTo(part.Points, 0);
                mesh.TextureCoordinates.CopyTo(part.UV, 0);
                var photo = item.Material as EmissiveMaterial;
                if (photo != null)
                {
                    var image = (BitmapSource)((ImageBrush)photo.Brush).ImageSource;
                    var source = new FormatConvertedBitmap(image, PixelFormats.Bgra32, null, 0);
                    part.Width = source.PixelWidth;
                    part.Height = source.PixelHeight;
                    part.Texture = new int[part.Width * part.Height];
                    source.CopyPixels(part.Texture, part.Width * 4, 0);
                }
                else
                {
                    var paint = (DiffuseMaterial)((MaterialGroup)item.Material).Children[0];
                    var rgb = ((SolidColorBrush)paint.Brush).Color;
                    part.Color = (rgb.R << 16) | (rgb.G << 8) | rgb.B;
                }
                parts.Add(part);
            }
        }

        internal BitmapSource Render(Matrix3D rotation, double width, double height, double span)
        {
            double scale = Math.Min(2, 800 / Math.Max(width, height));
            int w = Math.Max(1, (int)(width * scale)), h = Math.Max(1, (int)(height * scale));
            if (frame == null || frame.PixelWidth != w || frame.PixelHeight != h)
            {
                frame = new WriteableBitmap(w, h, 96, 96, PixelFormats.Bgra32, null);
                colors = new int[w*h];
                depth = new double[w*h];
            }
            Array.Clear(colors, 0, colors.Length);
            rotation.Scale(new Vector3D(w / span, -w / span, 1));
            rotation.Translate(new Vector3D(w * 0.5, h * 0.5, 0));
            foreach (var part in parts)
            {
                for (int i = 0; i < part.Points.Length; i += 3)
                {
                    Point3D a = rotation.Transform(part.Points[i]);
                    Point3D b = rotation.Transform(part.Points[i+1]);
                    Point3D c = rotation.Transform(part.Points[i+2]);
                    Vector3D s = b-a, t = c-a;
                    double det = s.X*t.Y - s.Y*t.X;
                    if (det >= -1e-7) continue;
                    int left = Math.Max(0, (int)Math.Min(a.X, Math.Min(b.X, c.X)));
                    int top = Math.Max(0, (int)Math.Min(a.Y, Math.Min(b.Y, c.Y)));
                    int right = Math.Min(w-1, (int)Math.Max(a.X, Math.Max(b.X, c.X)));
                    int bottom = Math.Min(h-1, (int)Math.Max(a.Y, Math.Max(b.Y, c.Y)));
                    Point origin = part.UV[i];
                    Vector du = part.UV[i+1] - origin, dv = part.UV[i+2] - origin;
                    for (int y = top; y <= bottom; y++)
                    for (int x = left; x <= right; x++)
                    {
                        double dx = x+0.5-a.X, dy = y+0.5-a.Y;
                        double u = (dx*t.Y-dy*t.X)/det, v = (dy*s.X-dx*s.Y)/det;
                        if (u < -1e-7 || v < -1e-7 || u+v > 1.0000001) continue;
                        int pixel = y*w+x;
                        double z = a.Z + u*s.Z + v*t.Z;
                        if (colors[pixel] != 0 && depth[pixel] >= z) continue;
                        depth[pixel] = z;
                        int color = part.Color;
                        if (part.Texture != null)
                        {
                            color = part.Sample(origin.X + u*du.X + v*dv.X, origin.Y + u*du.Y + v*dv.Y);
                        }
                        colors[pixel] = color | unchecked((int)0xff000000);
                    }
                }
            }
            frame.WritePixels(new Int32Rect(0, 0, w, h), colors, w*4, 0);
            return frame;
        }
    }
}
