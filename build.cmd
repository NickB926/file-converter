@echo off
rem Builds FileConverter.exe with the C# compiler that is already part of Windows.
setlocal
cd /d "%~dp0"
set NET=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319
"%NET%\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /out:FileConverter.exe ^
  /lib:"%NET%\WPF" /r:PresentationCore.dll /r:PresentationFramework.dll /r:WindowsBase.dll ^
  /r:"%NET%\System.Xaml.dll" /r:System.Windows.Forms.dll ^
  /resource:src\MainWindow.xaml,MainWindow.xaml src\App.cs src\Converter.cs
if errorlevel 1 exit /b 1
echo Built FileConverter.exe
