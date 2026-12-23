"use client";

import { useEffect, useState } from "react";
import Login from "@/components/app/Login";
import Shell from "@/components/app/Shell";
import { API } from "@/components/app/store";

export default function Page() {
  const [state, setState] = useState<"boot" | "out" | "in">("boot");
  const [name, setName] = useState("");

  useEffect(() => {
    const t = localStorage.getItem("aetheric-auth-token");
    setName(localStorage.getItem("aetheric-user-name") || "");
    if (!t) return setState("out");
    fetch(`${API}/auth/me`, { headers: { Authorization: `Bearer ${t}` } })
      .then((r) => {
        if (r.status === 401 || r.status === 403) {
          localStorage.removeItem("aetheric-auth-token");
          setState("out");
        } else setState("in");
      })
      .catch(() => setState("in"));
  }, []);

  if (state === "boot") return <div className="h-screen" />;
  if (state === "out")
    return (
      <Login
        onDone={(t, n) => {
          localStorage.setItem("aetheric-auth-token", t);
          if (n) localStorage.setItem("aetheric-user-name", n);
          setName(n || "");
          setState("in");
        }}
      />
    );
  return (
    <Shell
      name={name}
      onLogout={() => {
        localStorage.removeItem("aetheric-auth-token");
        localStorage.removeItem("aetheric-user-name");
        setState("out");
      }}
    />
  );
}
