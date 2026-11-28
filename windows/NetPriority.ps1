# NetPriority for Windows — choose whether Wi-Fi or Ethernet is used first.
# Windows picks the default route with the lowest (route metric + interface metric),
# so we give the adapters ordered interface metrics (10, 20, 30, ...).
# Requires Windows 10/11, Windows PowerShell 5.1. Runs elevated (UAC prompt).

$ErrorActionPreference = 'Stop'

# ---- self-elevate -----------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden `
        -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -File `"$PSCommandPath`""
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# ---- data -------------------------------------------------------------------
function Get-DefaultIfIndex {
    $best = $null; $bestMetric = [int]::MaxValue
    foreach ($r in @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)) {
        $ifm = (Get-NetIPInterface -InterfaceIndex $r.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
        if ($null -eq $ifm) { continue }
        $m = $r.RouteMetric + $ifm
        if ($m -lt $bestMetric) { $bestMetric = $m; $best = $r.ifIndex }
    }
    return $best
}

function Get-Adapters {
    $defaultIdx = Get-DefaultIfIndex
    $list = foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) {
        $ipif = Get-NetIPInterface -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        if (-not $ipif) { continue }
        $ip = (Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
               Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1).IPAddress
        $isWifi = ($a.NdisPhysicalMedium -eq 9) -or ($a.MediaType -like '*802.11*') -or ($a.Name -match 'Wi-?Fi|WLAN|Wireless')
        [pscustomobject]@{
            Index     = [int]$a.ifIndex
            Name      = $a.Name
            Desc      = $a.InterfaceDescription
            Kind      = $(if ($isWifi) { 'wifi' } else { 'ethernet' })
            Up        = ($a.Status -eq 'Up')
            IP        = $ip
            Metric    = [int]$ipif.InterfaceMetric
            Auto      = ($ipif.AutomaticMetric -eq 'Enabled')
            InUse     = ($a.ifIndex -eq $defaultIdx)
            Latency   = $null
        }
    }
    @($list | Sort-Object Metric, Name)
}

function Set-Order($ordered) {
    $m = 10
    foreach ($a in $ordered) {
        Set-NetIPInterface -InterfaceIndex $a.Index -AddressFamily IPv4 -InterfaceMetric $m -ErrorAction SilentlyContinue
        Set-NetIPInterface -InterfaceIndex $a.Index -AddressFamily IPv6 -InterfaceMetric $m -ErrorAction SilentlyContinue
        $m += 10
    }
}

function Reset-Auto($all) {
    foreach ($a in $all) {
        Set-NetIPInterface -InterfaceIndex $a.Index -AutomaticMetric Enabled -ErrorAction SilentlyContinue
    }
}

function Measure-Latency($a) {
    if (-not $a.IP) { return $null }
    $out = & ping.exe -n 3 -w 1500 -S $a.IP 1.1.1.1 2>$null | Out-String
    $m = [regex]::Matches($out, '(\d+)\s?ms')
    if ($m.Count -gt 0) { return [int]$m[$m.Count - 1].Groups[1].Value }
    return $null
}

# ---- UI ---------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NetPriority" Width="540" Height="680" WindowStartupLocation="CenterScreen"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="CanMinimize"
        FontFamily="Segoe UI Variable Text, Segoe UI" Foreground="White">
  <Window.Resources>
    <SolidColorBrush x:Key="Glass" Color="#26FFFFFF"/>
    <SolidColorBrush x:Key="GlassHover" Color="#40FFFFFF"/>
    <SolidColorBrush x:Key="GlassBorder" Color="#4DFFFFFF"/>
    <Style x:Key="GlassBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="{StaticResource Glass}"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="14"
                    BorderBrush="{StaticResource GlassBorder}" BorderThickness="1" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{StaticResource GlassHover}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{StaticResource Glass}"/>
      <Setter Property="BorderBrush" Value="{StaticResource GlassBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="20"/>
      <Setter Property="Padding" Value="16"/>
    </Style>
  </Window.Resources>

  <Border CornerRadius="22" BorderBrush="{StaticResource GlassBorder}" BorderThickness="1" ClipToBounds="True">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#F21A2E66" Offset="0"/>
        <GradientStop Color="#F20D4D6B" Offset="0.6"/>
        <GradientStop Color="#F2264A5E" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Grid Margin="22,10,22,20">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <!-- title bar -->
      <Grid x:Name="TitleBar" Grid.Row="0" Background="Transparent" Height="34">
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
          <Button x:Name="BtnMin" Content="&#xE921;" FontFamily="Segoe MDL2 Assets" FontSize="10" Width="34" Height="26"
                  Style="{StaticResource GlassBtn}" Padding="0" Margin="0,0,6,0"/>
          <Button x:Name="BtnClose" Content="&#xE8BB;" FontFamily="Segoe MDL2 Assets" FontSize="10" Width="34" Height="26"
                  Style="{StaticResource GlassBtn}" Padding="0"/>
        </StackPanel>
      </Grid>

      <!-- header -->
      <Grid Grid.Row="1" Margin="0,0,0,14">
        <StackPanel>
          <TextBlock Text="NetPriority" FontSize="30" FontWeight="Bold"/>
          <TextBlock Text="Διάλεξε ποιο δίκτυο χρησιμοποιεί πρώτα ο υπολογιστής" Opacity="0.7" FontSize="13"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
          <Button x:Name="BtnPing" Style="{StaticResource GlassBtn}" Margin="0,0,8,0" ToolTip="Μέτρηση καθυστέρησης">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xEC4A;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,6,0"/>
              <TextBlock Text="Ping"/>
            </StackPanel>
          </Button>
          <Button x:Name="BtnRefresh" Style="{StaticResource GlassBtn}" ToolTip="Ανανέωση">
            <TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets"/>
          </Button>
        </StackPanel>
      </Grid>

      <!-- hero -->
      <Border Grid.Row="2" Style="{StaticResource Card}" CornerRadius="24" Margin="0,0,0,12">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Border x:Name="HeroIconBg" Width="54" Height="54" CornerRadius="27" Background="#552E7BFF" BorderBrush="{StaticResource GlassBorder}" BorderThickness="1">
            <TextBlock x:Name="HeroIcon" FontFamily="Segoe MDL2 Assets" FontSize="24" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <StackPanel Grid.Column="1" Margin="14,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="ΧΡΗΣΙΜΟΠΟΙΕΙΤΑΙ ΤΩΡΑ" FontSize="10" FontWeight="Bold" Opacity="0.6"/>
            <TextBlock x:Name="HeroName" FontSize="18" FontWeight="SemiBold"/>
            <TextBlock x:Name="HeroSub" FontSize="12" Opacity="0.7"/>
          </StackPanel>
          <TextBlock x:Name="HeroLatency" Grid.Column="2" FontSize="26" FontWeight="Bold" VerticalAlignment="Center"/>
        </Grid>
      </Border>

      <!-- quick switch -->
      <Grid Grid.Row="3" Margin="0,0,0,14">
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="10"/><ColumnDefinition/></Grid.ColumnDefinitions>
        <Button x:Name="BtnWifi" Style="{StaticResource GlassBtn}" Padding="14,12">
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="&#xE701;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/>
            <TextBlock Text="Wi-Fi πρώτα" FontWeight="SemiBold"/>
          </StackPanel>
        </Button>
        <Button x:Name="BtnEth" Grid.Column="2" Style="{StaticResource GlassBtn}" Padding="14,12">
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="&#xE839;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/>
            <TextBlock Text="Ethernet πρώτα" FontWeight="SemiBold"/>
          </StackPanel>
        </Button>
      </Grid>

      <Grid Grid.Row="4" Margin="2,0,2,8">
        <TextBlock Text="Σειρά προτεραιότητας" FontSize="15" FontWeight="SemiBold"/>
        <CheckBox x:Name="ChkActive" Content="Μόνο ενεργά" Foreground="White" HorizontalAlignment="Right" IsChecked="True"/>
      </Grid>

      <!-- list -->
      <ListBox x:Name="List" Grid.Row="5" Background="Transparent" BorderThickness="0"
               ScrollViewer.HorizontalScrollBarVisibility="Disabled" HorizontalContentAlignment="Stretch">
        <ListBox.ItemContainerStyle>
          <Style TargetType="ListBoxItem">
            <Setter Property="Margin" Value="0,0,0,8"/>
            <Setter Property="Template">
              <Setter.Value>
                <ControlTemplate TargetType="ListBoxItem">
                  <Border x:Name="c" Background="{StaticResource Glass}" BorderBrush="{StaticResource GlassBorder}"
                          BorderThickness="1" CornerRadius="16" Padding="12,10">
                    <ContentPresenter/>
                  </Border>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsSelected" Value="True">
                      <Setter TargetName="c" Property="Background" Value="#552E7BFF"/>
                    </Trigger>
                    <Trigger Property="IsMouseOver" Value="True">
                      <Setter TargetName="c" Property="BorderBrush" Value="#99FFFFFF"/>
                    </Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </Setter.Value>
            </Setter>
          </Style>
        </ListBox.ItemContainerStyle>
        <ListBox.ItemTemplate>
          <DataTemplate>
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <Border Width="26" Height="26" CornerRadius="13" Background="{StaticResource Glass}" BorderBrush="{StaticResource GlassBorder}" BorderThickness="1">
                <TextBlock Text="{Binding Rank}" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <TextBlock Grid.Column="1" Text="{Binding Glyph}" FontFamily="Segoe MDL2 Assets" FontSize="18"
                         Foreground="{Binding GlyphColor}" Margin="12,0" VerticalAlignment="Center"/>
              <StackPanel Grid.Column="2" VerticalAlignment="Center">
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="{Binding Name}" FontSize="14" FontWeight="SemiBold"/>
                  <Border Background="#4022C55E" CornerRadius="8" Padding="6,1" Margin="8,0,0,0" Visibility="{Binding BadgeVis}">
                    <TextBlock Text="ΕΝΕΡΓΟ" FontSize="10" FontWeight="Bold" Foreground="#4ADE80"/>
                  </Border>
                </StackPanel>
                <TextBlock Text="{Binding Sub}" FontSize="11" Opacity="0.65" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
              <TextBlock Grid.Column="3" Text="{Binding LatencyText}" FontWeight="SemiBold" Foreground="{Binding LatencyColor}"
                         VerticalAlignment="Center" Margin="8,0"/>
              <Ellipse Grid.Column="4" Width="9" Height="9" Fill="{Binding Dot}" VerticalAlignment="Center"/>
            </Grid>
          </DataTemplate>
        </ListBox.ItemTemplate>
      </ListBox>

      <!-- footer -->
      <Grid Grid.Row="6" Margin="0,8,0,0">
        <StackPanel Orientation="Horizontal">
          <Button x:Name="BtnUp" Style="{StaticResource GlassBtn}" Margin="0,0,6,0" ToolTip="Πάνω">
            <TextBlock Text="&#xE70E;" FontFamily="Segoe MDL2 Assets"/>
          </Button>
          <Button x:Name="BtnDown" Style="{StaticResource GlassBtn}" Margin="0,0,10,0" ToolTip="Κάτω">
            <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets"/>
          </Button>
          <TextBlock x:Name="Status" VerticalAlignment="Center" FontSize="12" Opacity="0.85" MaxWidth="150" TextWrapping="Wrap"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
          <Button x:Name="BtnAuto" Style="{StaticResource GlassBtn}" Margin="0,0,6,0" Content="Αυτόματο"
                  ToolTip="Επαναφορά στην αυτόματη επιλογή των Windows"/>
          <Button x:Name="BtnUndo" Style="{StaticResource GlassBtn}" Margin="0,0,6,0" Content="Αναίρεση"/>
          <Button x:Name="BtnApply" Style="{StaticResource GlassBtn}" Background="#CC2E7BFF" Content="Εφαρμογή" FontWeight="SemiBold"/>
        </StackPanel>
      </Grid>
    </Grid>
  </Border>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in 'TitleBar','BtnMin','BtnClose','BtnPing','BtnRefresh','HeroIcon','HeroIconBg','HeroName','HeroSub','HeroLatency',
               'BtnWifi','BtnEth','ChkActive','List','BtnUp','BtnDown','Status','BtnAuto','BtnUndo','BtnApply') {
    $ui[$n] = $window.FindName($n)
}

$GlyphWifi = [string][char]0xE701
$GlyphEth  = [string][char]0xE839
$script:adapters  = @()
$script:latencies = @{}
$script:dirty     = $false

function Brush($hex) { (New-Object Windows.Media.BrushConverter).ConvertFromString($hex) }

function Set-Status($text, $isError = $false) {
    $ui.Status.Text = $text
    $ui.Status.Foreground = Brush $(if ($isError) { '#FBBF24' } else { '#4ADE80' })
}

function Get-Visible {
    if ($ui.ChkActive.IsChecked) { @($script:adapters | Where-Object { $_.Up -or $_.Kind -eq 'wifi' }) }
    else { @($script:adapters) }
}

function Render {
    $selName = if ($ui.List.SelectedItem) { $ui.List.SelectedItem.Name } else { $null }
    $rows = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $rank = 0
    foreach ($a in $script:adapters) {
        $rank++
        if (-not ((Get-Visible) -contains $a)) { continue }
        $lat = $script:latencies[$a.Name]
        $sub = $a.Desc
        if ($a.IP) { $sub = "$($a.IP) · $sub" } elseif ($a.Up) { $sub = "Χωρίς IP · $sub" } else { $sub = "Αποσυνδεδεμένο · $sub" }
        $rows.Add([pscustomobject]@{
            Name         = $a.Name
            Rank         = $rank
            Glyph        = $(if ($a.Kind -eq 'wifi') { $GlyphWifi } else { $GlyphEth })
            GlyphColor   = Brush $(if (-not $a.IP) { '#99FFFFFF' } elseif ($a.Kind -eq 'wifi') { '#60A5FA' } else { '#FB923C' })
            Sub          = $sub
            BadgeVis     = $(if ($a.InUse) { 'Visible' } else { 'Collapsed' })
            LatencyText  = $(if ($null -ne $lat) { "$lat ms" } else { '' })
            LatencyColor = Brush $(if ($lat -lt 40) { '#4ADE80' } elseif ($lat -lt 100) { '#FACC15' } else { '#F87171' })
            Dot          = Brush $(if ($a.IP) { '#22C55E' } elseif ($a.Up) { '#F59E0B' } else { '#66FFFFFF' })
        })
    }
    $ui.List.ItemsSource = $rows
    if ($selName) { $ui.List.SelectedItem = ($rows | Where-Object { $_.Name -eq $selName } | Select-Object -First 1) }

    $cur = $script:adapters | Where-Object { $_.InUse } | Select-Object -First 1
    if ($cur) {
        $ui.HeroIcon.Text = $(if ($cur.Kind -eq 'wifi') { $GlyphWifi } else { $GlyphEth })
        $ui.HeroIconBg.Background = Brush $(if ($cur.Kind -eq 'wifi') { '#662E7BFF' } else { '#66F97316' })
        $ui.HeroName.Text = $cur.Name
        $ui.HeroSub.Text  = "$($cur.IP) · $($cur.Desc)"
        $l = $script:latencies[$cur.Name]
        $ui.HeroLatency.Text = $(if ($null -ne $l) { "$l ms" } else { '' })
    } else {
        $ui.HeroIcon.Text = [string][char]0xEB55
        $ui.HeroName.Text = 'Χωρίς σύνδεση'
        $ui.HeroSub.Text  = ''
        $ui.HeroLatency.Text = ''
    }

    $first = $script:adapters | Select-Object -First 1
    $ui.BtnWifi.Background = Brush $(if ($first -and $first.Kind -eq 'wifi')     { '#CC2E7BFF' } else { '#26FFFFFF' })
    $ui.BtnEth.Background  = Brush $(if ($first -and $first.Kind -eq 'ethernet') { '#CCF97316' } else { '#26FFFFFF' })
    $ui.BtnApply.IsEnabled = $script:dirty
    $ui.BtnUndo.IsEnabled  = $script:dirty
}

function Reload {
    $script:adapters = Get-Adapters
    $script:dirty = $false
    Render
}

function Apply-Order {
    try {
        Set-Order $script:adapters
        Set-Status 'Η σειρά αποθηκεύτηκε'
    } catch {
        Set-Status "Σφάλμα: $($_.Exception.Message)" $true
    }
    Start-Sleep -Milliseconds 800
    Reload
}

function Move-Selected($delta) {
    $sel = $ui.List.SelectedItem
    if (-not $sel) { return }
    $vis = Get-Visible
    $vi = [array]::IndexOf(@($vis.Name), $sel.Name)
    $ni = $vi + $delta
    if ($ni -lt 0 -or $ni -ge $vis.Count) { return }
    $list = [System.Collections.ArrayList]@($script:adapters)
    $a = [array]::IndexOf(@($list.Name), $vis[$vi].Name)
    $b = [array]::IndexOf(@($list.Name), $vis[$ni].Name)
    $tmp = $list[$a]; $list[$a] = $list[$b]; $list[$b] = $tmp
    $script:adapters = @($list)
    $script:dirty = $true
    Render
}

function Prioritize($kind) {
    $script:adapters = @($script:adapters | Where-Object { $_.Kind -eq $kind }) + @($script:adapters | Where-Object { $_.Kind -ne $kind })
    Apply-Order
}

# ---- events -----------------------------------------------------------------
$ui.TitleBar.Add_MouseLeftButtonDown({ $window.DragMove() })
$ui.BtnClose.Add_Click({ $window.Close() })
$ui.BtnMin.Add_Click({ $window.WindowState = 'Minimized' })
$ui.BtnRefresh.Add_Click({ Set-Status ''; Reload })
$ui.BtnWifi.Add_Click({ Prioritize 'wifi' })
$ui.BtnEth.Add_Click({ Prioritize 'ethernet' })
$ui.BtnUp.Add_Click({ Move-Selected -1 })
$ui.BtnDown.Add_Click({ Move-Selected 1 })
$ui.BtnApply.Add_Click({ Apply-Order })
$ui.BtnUndo.Add_Click({ Set-Status ''; Reload })
$ui.ChkActive.Add_Click({ Render })
$ui.BtnAuto.Add_Click({
    Reset-Auto $script:adapters
    Set-Status 'Επαναφορά σε αυτόματο'
    Start-Sleep -Milliseconds 800
    Reload
})
$ui.BtnPing.Add_Click({
    Set-Status 'Ping…'
    $window.Cursor = [Windows.Input.Cursors]::Wait
    $window.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::Render)
    foreach ($a in $script:adapters) {
        if ($a.IP) { $script:latencies[$a.Name] = Measure-Latency $a }
    }
    $window.Cursor = $null
    Set-Status ''
    Render
})

Reload
[void]$window.ShowDialog()
