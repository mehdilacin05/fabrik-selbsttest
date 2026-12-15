import type { Metadata } from "next";

export const metadata: Metadata = {
  title: "Selbsttest",
  description: "Referenz-App des Kit-Selbsttests",
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="de">
      <body>{children}</body>
    </html>
  );
}
