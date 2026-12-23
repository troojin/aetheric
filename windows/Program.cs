using System;
using System.Windows.Forms;

namespace Aetheric;

public static class Program
{
    [STAThread]
    public static void Main()
    {
        ApplicationConfiguration.Initialize();
        Start();
    }

    public static void Start()
    {
        Application.Run(new MainForm());
    }
}
