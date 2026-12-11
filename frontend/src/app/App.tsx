import { Routes, Route, Link } from 'react-router';
import { AppLayout } from '../layouts/AppLayout';
import { Home } from '../pages/Home';
import { PageHeading } from '../components/ui';
export function App() { return <Routes><Route element={<AppLayout />}><Route index element={<Home />} /><Route path="about" element={<><PageHeading>About EPMS</PageHeading><p>Single-organization project management workspace.</p></>} /><Route path="*" element={<><PageHeading>Page not found</PageHeading><Link to="/">Return home</Link></>} /></Route></Routes>; }
