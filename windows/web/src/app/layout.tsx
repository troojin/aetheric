import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "Aetheric",
  description: "Aetheric Windows WebView2 Interface",
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
