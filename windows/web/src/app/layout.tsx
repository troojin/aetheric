import type { Metadata } from "next";
import CustomNavbar from "@/components/layout/CustomNavbar";
import { I18nProvider } from "@/components/layout/I18nProvider";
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
    <html lang="en" className="h-full antialiased">
      <body className="min-h-full text-white font-sans selection:bg-white selection:text-black">
        <I18nProvider>
          <CustomNavbar />
          {children}
        </I18nProvider>
      </body>
    </html>
  );
}
